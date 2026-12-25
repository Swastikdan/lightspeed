package main

import (
	"encoding/json"
	"net"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

// Advertisements are hints only. TLS must prove the selected certificate.
type beacon struct {
	Lightspeed int
	ID, Name   string
	Query      bool
}

func (n *Node) announce(ip net.IP, query bool) {
	if ip.To4() == nil || n.udp == nil || n.hidden.Load() {
		return
	}
	b, _ := json.Marshal(beacon{1, n.id, n.name, query})
	n.udp.WriteToUDP(b, &net.UDPAddr{IP: ip, Port: port})
}
func (n *Node) persist() {
	saved := map[string]Peer{}
	for id, p := range n.saved {
		if p.Known {
			saved[id] = p
		}
	}
	if store(filepath.Join(n.dir, "devices.json"), saved) != nil {
		n.status("Could not save paired devices")
	}
}
func (n *Node) remember(p Peer) {
	n.mu.Lock()
	p.Known = true
	n.saved[p.ID] = p
	n.seen[p.ID] = time.Now()
	n.persist()
	n.mu.Unlock()
	n.list()
}
func (n *Node) peer(id string) Peer { n.mu.Lock(); defer n.mu.Unlock(); return n.saved[id] }
func (n *Node) list() {
	n.mu.Lock()
	var peers []Peer
	for id, p := range n.saved {
		p.Online = time.Since(n.seen[id]) < 10*time.Second
		if !p.Online && !p.Known {
			delete(n.saved, id)
			delete(n.seen, id)
			continue
		}
		peers = append(peers, p)
	}
	n.mu.Unlock()
	sort.Slice(peers, func(i, j int) bool {
		if peers[i].Known != peers[j].Known {
			return peers[i].Known
		}
		return peers[i].Name+peers[i].ID < peers[j].Name+peers[j].ID
	})
	var ips []string
	addrs, _ := net.InterfaceAddrs()
	for _, addr := range addrs {
		if v, ok := addr.(*net.IPNet); ok && v.IP.To4() != nil && v.IP.IsPrivate() {
			ips = append(ips, v.IP.String())
		}
	}
	n.emit(Event{Type: "peers", Peers: peers, Hidden: n.hidden.Load(), Local: strings.Join(ips, " · ")})
}
func (n *Node) discover() {
	n.list()
	udp, e := net.ListenUDP("udp4", &net.UDPAddr{Port: port})
	if e != nil {
		n.status("Discovery unavailable: " + e.Error())
		return
	}
	n.udp = udp
	go func() {
		for {
			n.announce(net.IPv4bcast, false)
			// Directed broadcasts also reach Wi-Fi when another adapter owns the default route.
			addrs, _ := net.InterfaceAddrs()
			for _, a := range addrs {
				if v, ok := a.(*net.IPNet); ok && v.IP.To4() != nil && v.IP.IsPrivate() && len(v.Mask) == 4 {
					ip := append(net.IP(nil), v.IP.To4()...)
					for i := range ip {
						ip[i] |= ^v.Mask[i]
					}
					n.announce(ip, false)
				}
			}
			n.list()
			time.Sleep(3 * time.Second)
		}
	}()
	go func() {
		buf := make([]byte, 1024)
		for {
			size, addr, e := udp.ReadFromUDP(buf)
			if e != nil {
				return
			}
			if !localIP(addr.IP) {
				continue
			}
			var b beacon
			if json.Unmarshal(buf[:size], &b) != nil || b.Lightspeed != 1 || !validID(b.ID) || b.ID == n.id || label(b.Name) == "" {
				continue
			}
			n.mu.Lock()
			p, exists := n.saved[b.ID]
			if !exists && len(n.saved) >= 128 {
				n.mu.Unlock()
				continue
			}
			returned := p.Known && peerReturned(p.IP != addr.IP.String(), uint64(max(0, time.Since(n.seen[b.ID]).Milliseconds())))
			if returned {
				for id, a := range n.attempted {
					if a.peer == b.ID {
						delete(n.attempted, id)
					}
				}
			}
			if !p.Known {
				p.Name = label(b.Name)
			}
			p.IP = addr.IP.String()
			p.ID = b.ID
			n.saved[b.ID] = p
			n.seen[b.ID] = time.Now()
			n.mu.Unlock()
			if b.Query || !exists {
				n.announce(addr.IP, false)
			}
			if returned {
				n.signal()
			}
			if !exists || returned {
				n.list()
			}
		}
	}()
}
