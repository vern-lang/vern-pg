// Equivalent Go benchmark using github.com/jackc/pgx/v5 over a loopback PG v3 TCP server.
// Runs both single-row (20,000 x 1 row) and multi-row (1,000 x 100 rows) scenarios.
package main

import (
	"context"
	"encoding/binary"
	"fmt"
	"io"
	"net"
	"strconv"
	"time"

	"github.com/jackc/pgx/v5"
)

func appendFrame(dst []byte, tag byte, body []byte) []byte {
	dst = append(dst, tag, 0, 0, 0, 0)
	n := len(dst) - 4
	dst = append(dst, body...)
	binary.BigEndian.PutUint32(dst[n:n+4], uint32(len(body)+4))
	return dst
}

func appendCStr(dst []byte, s string) []byte {
	dst = append(dst, s...)
	return append(dst, 0)
}

func appendBE32(dst []byte, v uint32) []byte {
	var b [4]byte
	binary.BigEndian.PutUint32(b[:], v)
	return append(dst, b[:]...)
}

func appendBE16(dst []byte, v uint16) []byte {
	var b [2]byte
	binary.BigEndian.PutUint16(b[:], v)
	return append(dst, b[:]...)
}

func buildSingleRowReply() []byte {
	var out, rd, dr []byte
	rd = appendBE16(rd, 2)
	for _, col := range []string{"id", "name"} {
		rd = appendCStr(rd, col)
		rd = appendBE32(rd, 0)
		rd = appendBE16(rd, 0)
		rd = appendBE32(rd, 25)
		rd = appendBE16(rd, 0xffff)
		rd = appendBE32(rd, 0xffffffff)
		rd = appendBE16(rd, 0)
	}
	out = appendFrame(out, 'T', rd)

	dr = appendBE16(dr, 2)
	dr = appendBE32(dr, 2)
	dr = append(dr, "42"...)
	dr = appendBE32(dr, 5)
	dr = append(dr, "Alice"...)
	out = appendFrame(out, 'D', dr)

	out = appendFrame(out, 'C', appendCStr(nil, "SELECT 1"))
	out = appendFrame(out, 'Z', []byte{'I'})
	return out
}

func buildMultiRowReply(rowsPerQuery int) []byte {
	var out, rd []byte
	rd = appendBE16(rd, 3)
	for _, col := range []string{"id", "name", "email"} {
		rd = appendCStr(rd, col)
		rd = appendBE32(rd, 0)
		rd = appendBE16(rd, 0)
		rd = appendBE32(rd, 25)
		rd = appendBE16(rd, 0xffff)
		rd = appendBE32(rd, 0xffffffff)
		rd = appendBE16(rd, 0)
	}
	out = appendFrame(out, 'T', rd)

	for r := 0; r < rowsPerQuery; r++ {
		var dr []byte
		dr = appendBE16(dr, 3)
		idText := strconv.Itoa(r)
		dr = appendBE32(dr, uint32(len(idText)))
		dr = append(dr, idText...)
		dr = appendBE32(dr, 5)
		dr = append(dr, "Alice"...)
		dr = appendBE32(dr, 17)
		dr = append(dr, "alice@example.org"...)
		out = appendFrame(out, 'D', dr)
	}

	out = appendFrame(out, 'C', appendCStr(nil, fmt.Sprintf("SELECT %d", rowsPerQuery)))
	out = appendFrame(out, 'Z', []byte{'I'})
	return out
}

func serve(ln net.Listener, reply []byte, done chan struct{}) {
	defer close(done)
	conn, err := ln.Accept()
	if err != nil {
		return
	}
	defer conn.Close()
	if tc, ok := conn.(*net.TCPConn); ok {
		tc.SetNoDelay(true)
	}
	var hdr [4]byte
	if _, err := io.ReadFull(conn, hdr[:]); err != nil {
		return
	}
	slen := binary.BigEndian.Uint32(hdr[:])
	rest := make([]byte, slen-4)
	if _, err := io.ReadFull(conn, rest); err != nil {
		return
	}
	var init []byte
	init = appendFrame(init, 'R', []byte{0, 0, 0, 0})
	init = appendFrame(init, 'S', append(appendCStr(nil, "standard_conforming_strings"), "on\x00"...))
	init = appendFrame(init, 'S', append(appendCStr(nil, "client_encoding"), "UTF8\x00"...))
	init = appendFrame(init, 'Z', []byte{'I'})
	conn.Write(init)

	var fhdr [5]byte
	buf := make([]byte, 512)
	for {
		if _, err := io.ReadFull(conn, fhdr[:]); err != nil {
			return
		}
		total := binary.BigEndian.Uint32(fhdr[1:5])
		if total > 4 {
			if _, err := io.ReadFull(conn, buf[:total-4]); err != nil {
				return
			}
		}
		if fhdr[0] == 'Q' {
			if _, err := conn.Write(reply); err != nil {
				return
			}
		} else if fhdr[0] == 'X' {
			return
		}
	}
}

func runSingleRow() {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		panic(err)
	}
	defer ln.Close()
	done := make(chan struct{})
	go serve(ln, buildSingleRowReply(), done)

	ctx := context.Background()
	url := fmt.Sprintf("postgres://bench@%s/bench?sslmode=disable&default_query_exec_mode=simple_protocol", ln.Addr().String())
	conn, err := pgx.Connect(ctx, url)
	if err != nil {
		panic(err)
	}

	const iters = 20000
	rowsCount := 0
	t0 := time.Now()
	for i := 0; i < iters; i++ {
		rows, err := conn.Query(ctx, "SELECT id, name FROM users WHERE id = 42")
		if err != nil {
			panic(err)
		}
		for rows.Next() {
			var id, name string
			if err := rows.Scan(&id, &name); err != nil {
				panic(err)
			}
			rowsCount++
		}
		if err := rows.Err(); err != nil {
			panic(err)
		}
		rows.Close()
	}
	d := time.Since(t0)
	conn.Close(ctx)
	<-done
	us := float64(d.Microseconds()) / float64(iters)
	qps := float64(iters) / d.Seconds()
	fmt.Printf("[pgx/v5 TCP] single-row: %d queries in %d ms (%.2f us/q, %.1f q/s, rows=%d)\n", iters, d.Milliseconds(), us, qps, rowsCount)
}

func runMultiRow() {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		panic(err)
	}
	defer ln.Close()
	done := make(chan struct{})
	go serve(ln, buildMultiRowReply(100), done)

	ctx := context.Background()
	url := fmt.Sprintf("postgres://bench@%s/bench?sslmode=disable&default_query_exec_mode=simple_protocol", ln.Addr().String())
	conn, err := pgx.Connect(ctx, url)
	if err != nil {
		panic(err)
	}

	const iters = 1000
	rowsCount := 0
	t0 := time.Now()
	for i := 0; i < iters; i++ {
		rows, err := conn.Query(ctx, "SELECT id, name, email FROM users LIMIT 100")
		if err != nil {
			panic(err)
		}
		for rows.Next() {
			var id, name, email string
			if err := rows.Scan(&id, &name, &email); err != nil {
				panic(err)
			}
			rowsCount++
		}
		if err := rows.Err(); err != nil {
			panic(err)
		}
		rows.Close()
	}
	d := time.Since(t0)
	conn.Close(ctx)
	<-done
	fmt.Printf("[pgx/v5 TCP] 100 rows/q: %d q (%d rows) in %d ms\n", iters, rowsCount, d.Milliseconds())
}

func main() {
	runSingleRow()
	runMultiRow()
}
