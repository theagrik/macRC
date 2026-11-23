package ipc

import (
	"net"
	"os"
	"syscall"
)

func sameUser(c net.Conn) bool {
	u, ok := c.(*net.UnixConn)
	if !ok {
		return false
	}
	raw, e := u.SyscallConn()
	if e != nil {
		return false
	}
	valid := false
	raw.Control(func(fd uintptr) {
		v, err := syscall.GetsockoptUcred(int(fd), syscall.SOL_SOCKET, syscall.SO_PEERCRED)
		valid = err == nil && v.Uid == uint32(os.Getuid())
	})
	return valid
}
