// Nstance <https://nstance.dev>
// Copyright The Nstance Authors
// SPDX-License-Identifier: Apache-2.0

package google

import (
	"context"
	"errors"
	"fmt"
	"net"
	"strings"
	"time"

	"cloud.google.com/go/compute/apiv1/computepb"
	"google.golang.org/api/googleapi"
	"google.golang.org/protobuf/proto"

	"github.com/nstance-dev/nstance/v3/internal/server/infra/provider"
)

// AssignLeaderNetwork moves the reserved address using a Dynamic NIC without
// changing either server's permanent NIC.
// The old attachment must be released before the new leader can acquire it.
func (p *Provider) AssignLeaderNetwork(ctx context.Context, instanceID string, ln provider.LeaderNetwork) error {
	ctx, cancel := context.WithTimeout(ctx, 2*time.Minute)
	defer cancel()
	if net.ParseIP(ln.IP) == nil {
		return fmt.Errorf("invalid leader IP %q", ln.IP)
	}
	instance, err := p.instancesClient.Get(ctx, &computepb.GetInstanceRequest{
		Project: p.options.ProjectID, Zone: p.config.Zone, Instance: instanceID,
	})
	if err != nil {
		return fmt.Errorf("get leader instance: %w", err)
	}
	for _, nic := range instance.NetworkInterfaces {
		if nic.GetName() == "nic0.2" {
			if leaderNICMatches(nic, ln.IP) {
				return nil
			}
			return fmt.Errorf("instance %s already uses nic0.2 for another address", instanceID)
		}
	}

	for {
		address, err := p.computeService.Addresses.Get(p.options.ProjectID, p.config.Region, ln.AddressName).Context(ctx).Do()
		if err != nil {
			return fmt.Errorf("get reserved leader address: %w", err)
		}
		if !net.ParseIP(address.Address).Equal(net.ParseIP(ln.IP)) || address.AddressType != "INTERNAL" {
			return fmt.Errorf("reserved address %s does not match internal leader IP %s", ln.AddressName, ln.IP)
		}
		if len(address.Users) == 0 {
			for _, nic := range instance.NetworkInterfaces {
				if nic.GetSubnetwork() == address.Subnetwork {
					return fmt.Errorf("leader address requires a subnet separate from the permanent NIC")
				}
			}
			nic := &computepb.NetworkInterface{
				ParentNicName: proto.String("nic0"), Vlan: proto.Int32(2),
				Subnetwork: proto.String(address.Subnetwork),
				StackType:  proto.String("IPV4_ONLY"), NetworkIP: proto.String(ln.IP),
			}
			if net.ParseIP(ln.IP).To4() == nil {
				nic.StackType = proto.String("IPV6_ONLY")
				nic.NetworkIP = nil
				nic.Ipv6Address = proto.String(ln.IP)
				nic.InternalIpv6PrefixLength = proto.Int32(96)
			}
			op, err := p.instancesClient.AddNetworkInterface(ctx, &computepb.AddNetworkInterfaceInstanceRequest{
				Project: p.options.ProjectID, Zone: p.config.Zone, Instance: instanceID,
				NetworkInterfaceResource: nic,
			})
			if err != nil {
				return fmt.Errorf("add leader Dynamic NIC: %w", err)
			}
			return op.Wait(ctx)
		}
		for _, user := range address.Users {
			prefix := "projects/" + p.options.ProjectID + "/zones/" + p.config.Zone + "/instances/"
			_, name, ok := strings.Cut(user, prefix)
			if !ok || name == "" || strings.Contains(name, "/") {
				return fmt.Errorf("leader address is attached outside this shard's zone: %s", user)
			}
			if err := p.ReleaseLeaderNetwork(ctx, name, ln); err != nil {
				return err
			}
		}
		timer := time.NewTimer(time.Second)
		select {
		case <-ctx.Done():
			timer.Stop()
			return ctx.Err()
		case <-timer.C:
		}
	}
}

// ReleaseLeaderNetwork deletes only this instance's Dynamic NIC for the leader IP.
// A delayed release from a former leader cannot detach its successor's NIC.
func (p *Provider) ReleaseLeaderNetwork(ctx context.Context, instanceID string, ln provider.LeaderNetwork) error {
	instance, err := p.instancesClient.Get(ctx, &computepb.GetInstanceRequest{
		Project: p.options.ProjectID, Zone: p.config.Zone, Instance: instanceID,
	})
	if err != nil {
		var apiErr *googleapi.Error
		if errors.As(err, &apiErr) && apiErr.Code == 404 {
			return nil
		}
		return fmt.Errorf("get instance before releasing leader NIC: %w", err)
	}
	for _, nic := range instance.NetworkInterfaces {
		if nic.GetName() != "nic0.2" || !leaderNICMatches(nic, ln.IP) {
			continue
		}
		op, err := p.instancesClient.DeleteNetworkInterface(ctx, &computepb.DeleteNetworkInterfaceInstanceRequest{
			Project: p.options.ProjectID, Zone: p.config.Zone, Instance: instanceID,
			NetworkInterfaceName: nic.GetName(),
		})
		if err != nil {
			return fmt.Errorf("delete leader Dynamic NIC: %w", err)
		}
		return op.Wait(ctx)
	}
	return nil
}

// leaderNICMatches compares normalized IP addresses rather than IPv6 spellings.
func leaderNICMatches(nic *computepb.NetworkInterface, address string) bool {
	ip := net.ParseIP(address)
	return ip != nil && (ip.Equal(net.ParseIP(nic.GetNetworkIP())) || ip.Equal(net.ParseIP(nic.GetIpv6Address())))
}
