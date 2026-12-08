{ pkgs, ... }:

# Permanent VPN bypass: the standing version of the `vpnbypass` shell function
# (Mega: bash/functions/network.sh), for the hosts listed one per line in
# /var/lib/vpn-bypass/hosts. The list lives outside this (public) repo; edit
# it with `vpnbypass -p <host>` / `vpnbypass -P <host>`.
#
# Proton VPN's policy routing consults the main table first and ignores only
# its /0 default there ("lookup main suppress_prefixlength 0"), so a /32 or
# /128 host route in main sends that host out the physical NIC. Such routes
# vanish on reboot and whenever the uplink reconnects, and CDN addresses
# rotate, so a timer re-resolves the hosts every 5 minutes and a
# NetworkManager dispatcher hook re-applies them as soon as a link comes up.
#
# Routes carry protocol 202 (the shell function's ad-hoc ones use 201), so
# `vpnbypass -c` leaves them alone. An address stays routed for a day after it
# was last resolved, so a browser still holding an older answer bypasses too.
#
# Each host is resolved through the system resolver (CoreDNS → 1.1.1.1) and
# through Firefox's own DoH resolver (network.trr.uri, TRR mode 3). CloudFront
# hands the two different edges for some names, and only the browser's answer
# decides where its traffic goes.
#
# Caveat: these sites see the real IP, and CDN addresses are shared, so any
# other site served from the same Cloudflare/CloudFront address skips the VPN
# as well.

let
    # DoH endpoints (host/path) to resolve through besides the system resolver.
    # Keep in step with network.trr.uri in the Firefox profiles.
    dohResolvers = [ "private.canadianshield.cira.ca/dns-query" ];

    sync = pkgs.writeShellApplication {
        name = "vpn-bypass-sync";
        runtimeInputs = with pkgs; [ coreutils gawk gnugrep getent dnsutils iproute2 ];
        text = ''
proto=202
retain=86400                                     # seconds an address stays routed
hosts_file=''${HOSTS_FILE:-/var/lib/vpn-bypass/hosts}
state=''${STATE_DIR:-/run/vpn-bypass}/seen       # "<ip> <last seen epoch> <host>"
doh_resolvers=( ${toString dohResolvers} )
now=$(date +%s)

# DRY_RUN=1 prints the route changes instead of making them.
run() {
    if [[ -n ''${DRY_RUN:-} ]]; then echo "+ $*"; else "$@"; fi
}

mapfile -t hosts < <(
    [[ -r "$hosts_file" ]] && grep -v '^[[:space:]]*\(#\|$\)' "$hosts_file" \
        | awk '{ print tolower($1) }' | sort -u
)

# Lowest-metric IPv4 default in the main table that isn't a VPN device.
gw4="" dev=""
read -r gw4 dev < <(ip -4 route show default table main | awk '
    { g = d = ""; m = 0
      for (i = 1; i < NF; i++) {
          if ($i == "via")    g = $(i+1)
          if ($i == "dev")    d = $(i+1)
          if ($i == "metric") m = $(i+1)
      }
      if (g != "" && d !~ /^(proton|wg|tun|tap|ipv6leak|pvpn)/) print m, g, d }' \
    | sort -n | awk 'NR == 1 { print $2, $3 }') || true

# IPv6 router (link-local) on that same interface, if it has one.
gw6=""
if [[ -n "$dev" ]]; then
    gw6=$(ip -6 route show default table main dev "$dev" \
        | awk '{ for (i = 1; i < NF; i++) if ($i == "via") { print $(i+1); exit } }') || true
fi

resolve() {
    local host=$1 doh type
    getent ahostsv4 "$host" | awk '{ print $1 }' || true
    getent ahostsv6 "$host" | awk '$1 !~ /^::ffff:/ { print $1 }' || true
    for doh in "''${doh_resolvers[@]}"; do
        for type in A AAAA; do
            dig +short +time=3 +tries=1 +https="/''${doh#*/}" "@''${doh%%/*}" "$host" "$type" || true
        done
    done
}

# Merge fresh answers into the remembered ones; forget addresses not seen
# within $retain and those of hosts no longer listed.
mkdir -p "''${state%/*}"
{
    [[ -r "$state" ]] && cat "$state"
    for host in "''${hosts[@]}"; do
        resolve "$host" | awk -v t="$now" -v h="$host" '{ print $1, t, h }'
    done
} | awk -v cutoff=$((now - retain)) -v listed="''${hosts[*]}" '
    BEGIN { n = split(listed, l, " "); for (i = 1; i <= n; i++) keep[l[i]] = 1 }
    ($1 ~ /^[0-9]+(\.[0-9]+)+$/ || $1 ~ /^[0-9a-fA-F]*:[0-9a-fA-F:]*$/) \
        && $2 >= cutoff && ($3 in keep) {
        if (!($1 in last) || $2 > last[$1]) { last[$1] = $2; name[$1] = $3 }
    }
    END { for (ip in last) print ip, last[ip], name[ip] }' \
    | sort > "$state.new"
mv "$state.new" "$state"

declare -A want=() have=()
while read -r ip _ host; do want[$ip]=$host; done < "$state"

# Addresses routed now (an "unreachable" route prints its type first).
while read -r ip; do have[$ip]=1; done < <(
    { ip -4 route show table main proto "$proto"; ip -6 route show table main proto "$proto"; } \
        | awk '{ d = ($1 == "unreachable") ? $2 : $1; sub(/\/(32|128)$/, "", d); print d }'
)

if [[ -z "$gw4" ]]; then
    echo "No physical default route in the main table; leaving routes as they are."
    exit 0
fi

for ip in "''${!want[@]}"; do
    if [[ "$ip" == *:* ]]; then
        if [[ -n "$gw6" ]]; then
            run ip -6 route replace "$ip/128" via "$gw6" dev "$dev" proto "$proto"
        else
            # No native IPv6 on this link: block it for the host so the
            # browser falls back to the IPv4 bypass instead of the tunnel.
            run ip -6 route replace unreachable "$ip/128" proto "$proto"
        fi
    else
        run ip -4 route replace "$ip/32" via "$gw4" dev "$dev" proto "$proto"
    fi
    [[ -n "''${have[$ip]:-}" ]] || echo "  ''${want[$ip]}  $ip  → $dev"
done

for ip in "''${!have[@]}"; do
    [[ -n "''${want[$ip]:-}" ]] && continue
    if [[ "$ip" == *:* ]]; then
        run ip -6 route del "$ip/128" table main proto "$proto"
    else
        run ip -4 route del "$ip/32" table main proto "$proto"
    fi
    echo "  $ip  removed"
done
        '';
    };
in {
    environment.systemPackages = [ sync ];

    systemd.services.vpn-bypass = {
        description = "Route the hosts in /var/lib/vpn-bypass/hosts around the VPN";
        serviceConfig = {
            Type = "oneshot";
            ExecStart = "${sync}/bin/vpn-bypass-sync";
            StateDirectory = "vpn-bypass";
            RuntimeDirectory = "vpn-bypass";
            RuntimeDirectoryPreserve = true;   # the "seen" list outlives each run
            CapabilityBoundingSet = [ "CAP_NET_ADMIN" ];
            NoNewPrivileges = true;
            ProtectSystem = "strict";
            ProtectHome = true;
            PrivateTmp = true;
            RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" "AF_INET6" "AF_NETLINK" ];
        };
    };

    systemd.timers.vpn-bypass = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
            OnBootSec = "30s";
            OnUnitActiveSec = "5min";
        };
    };

    # Re-apply as soon as a link comes up: the kernel drops a device's routes
    # when it goes down, and a Wi-Fi ↔ Ethernet switch changes the gateway.
    networking.networkmanager.dispatcherScripts = [{
        type = "basic";
        source = pkgs.writeShellScript "vpn-bypass-on-link-up" ''
case "''${2:-}" in
    up|dhcp4-change|dhcp6-change)
        ${pkgs.systemd}/bin/systemctl --no-block start vpn-bypass.service ;;
esac
        '';
    }];
}

# <> #
