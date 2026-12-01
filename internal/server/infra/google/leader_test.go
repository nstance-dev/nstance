// Nstance <https://nstance.dev>
// Copyright The Nstance Authors
// SPDX-License-Identifier: Apache-2.0

package google

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	compute "cloud.google.com/go/compute/apiv1"
	computev1 "google.golang.org/api/compute/v1"
	"google.golang.org/api/option"

	"github.com/nstance-dev/nstance/v2/internal/server/infra/provider"
)

// TestLeaderDynamicNIC verifies handover, repeated acquisition, stale release,
// and a failed handover when the old NIC cannot be detached, through the public provider API.
func TestLeaderDynamicNIC(t *testing.T) {
	for _, address := range []string{"10.2.0.7", "fd00:2::7"} {
		for _, refuseDelete := range []bool{false, true} {
			t.Run(fmt.Sprintf("%s/refuse=%t", address, refuseDelete), func(t *testing.T) {
				owner := "old"
				adds, deletes := 0, 0
				var added map[string]any
				server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
					w.Header().Set("Content-Type", "application/json")
					switch {
					case strings.HasSuffix(r.URL.Path, "/addresses/leader"):
						users := []string{}
						if owner != "" {
							users = append(users, "projects/project/zones/zone/instances/"+owner)
						}
						_ = json.NewEncoder(w).Encode(map[string]any{"address": address, "addressType": "INTERNAL", "subnetwork": "leader-subnet", "users": users})
					case strings.HasSuffix(r.URL.Path, "/deleteNetworkInterface"):
						if refuseDelete {
							http.Error(w, `{"error":{"code":403,"message":"denied"}}`, http.StatusForbidden)
							return
						}
						if !strings.Contains(r.URL.Path, "/instances/"+owner+"/") || r.URL.Query().Get("networkInterfaceName") != "nic0.2" {
							t.Error("deleted a NIC not owned by the previous leader")
						}
						deletes++
						owner = ""
						_, _ = fmt.Fprint(w, `{"name":"delete","status":"DONE"}`)
					case strings.HasSuffix(r.URL.Path, "/addNetworkInterface"):
						if owner != "" {
							t.Error("attached before the old address was released")
						}
						if err := json.NewDecoder(r.Body).Decode(&added); err != nil {
							t.Error(err)
						}
						adds++
						owner = "new"
						_, _ = fmt.Fprint(w, `{"name":"add","status":"DONE"}`)
					case strings.Contains(r.URL.Path, "/operations/"):
						_, _ = fmt.Fprint(w, `{"status":"DONE"}`)
					case strings.Contains(r.URL.Path, "/instances/"):
						name := r.URL.Path[strings.LastIndex(r.URL.Path, "/")+1:]
						nics := []map[string]any{{"name": "nic0", "subnetwork": "permanent-subnet", "ipv6Address": "fd00:1::9"}}
						if name == owner {
							field := "networkIP"
							if strings.Contains(address, ":") {
								field = "ipv6Address"
							}
							nics = append(nics, map[string]any{"name": "nic0.2", field: address, "subnetwork": "leader-subnet"})
						}
						_ = json.NewEncoder(w).Encode(map[string]any{"name": name, "networkInterfaces": nics})
					default:
						t.Errorf("unexpected request: %s %s", r.Method, r.URL)
						http.NotFound(w, r)
					}
				}))
				t.Cleanup(server.Close)
				ctx := context.Background()
				opts := []option.ClientOption{option.WithHTTPClient(server.Client()), option.WithEndpoint(server.URL)}
				instances, err := compute.NewInstancesRESTClient(ctx, opts...)
				if err != nil {
					t.Fatal(err)
				}
				t.Cleanup(func() { _ = instances.Close() })
				service, err := computev1.NewService(ctx, option.WithHTTPClient(server.Client()), option.WithEndpoint(server.URL+"/"))
				if err != nil {
					t.Fatal(err)
				}
				p := &Provider{instancesClient: instances, computeService: service, options: ProviderOptions{ProjectID: "project"}, config: provider.ProviderConfig{Region: "region", Zone: "zone"}}
				ln := provider.LeaderNetwork{IP: address, AddressName: "leader"}
				err = p.AssignLeaderNetwork(ctx, "new", ln)
				if refuseDelete {
					if err == nil || adds != 0 || owner != "old" {
						t.Fatalf("unsafe failed takeover: err=%v adds=%d owner=%s", err, adds, owner)
					}
					return
				}
				if err != nil {
					t.Fatal(err)
				}
				wantStack, field := "IPV4_ONLY", "networkIP"
				if strings.Contains(address, ":") {
					wantStack, field = "IPV6_ONLY", "ipv6Address"
					if _, exists := added["networkIP"]; exists {
						t.Fatal("IPv6-only leader requested IPv4")
					}
				}
				if added["stackType"] != wantStack || added[field] != address || added["parentNicName"] != "nic0" || added["vlan"] != float64(2) || added["subnetwork"] != "leader-subnet" {
					t.Fatalf("incorrect leader NIC: %+v", added)
				}
				if err := p.AssignLeaderNetwork(ctx, "new", ln); err != nil {
					t.Fatal(err)
				}
				if err := p.ReleaseLeaderNetwork(ctx, "old", ln); err != nil {
					t.Fatal(err)
				}
				if adds != 1 || deletes != 1 || owner != "new" {
					t.Fatalf("retry or stale release changed ownership: adds=%d deletes=%d owner=%s", adds, deletes, owner)
				}
				if err := p.ReleaseLeaderNetwork(ctx, "new", ln); err != nil {
					t.Fatal(err)
				}
				if owner != "" || deletes != 2 {
					t.Fatal("leader NIC was not released")
				}
			})
		}
	}
}
