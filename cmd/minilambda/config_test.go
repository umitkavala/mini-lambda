package main

import "testing"

func TestListenAddr(t *testing.T) {
	tests := []struct {
		configured, want string
		wantErr          bool
	}{
		{configured: "", want: "127.0.0.1:8080"},
		{configured: "127.0.0.1:9000", want: "127.0.0.1:9000"},
		{configured: "[::1]:9000", want: "[::1]:9000"},
		{configured: "0.0.0.0:9000", wantErr: true},
		{configured: "[::]:9000", wantErr: true},
		{configured: "192.168.1.10:9000", wantErr: true},
		{configured: ":9000", wantErr: true},
		{configured: "localhost:9000", wantErr: true},
		{configured: "127.0.0.1", wantErr: true},
	}
	for _, tt := range tests {
		t.Run(tt.configured, func(t *testing.T) {
			got, err := listenAddr(tt.configured)
			if (err != nil) != tt.wantErr {
				t.Fatalf("error = %v, want error: %t", err, tt.wantErr)
			}
			if got != tt.want {
				t.Errorf("addr = %q, want %q", got, tt.want)
			}
		})
	}
}
