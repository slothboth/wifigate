# router ns "R": br-lan 192.168.11.1, wan 9.9.9.1 -> ns "I" web server 9.9.9.9; clients A B C
ip netns add R; ip netns add I
ip -n R link set lo up; ip -n R link add br-lan type bridge; ip -n R addr add 192.168.11.1/24 dev br-lan; ip -n R link set br-lan up
ip link add wan netns R type veth peer name e0 netns I; ip -n R addr add 9.9.9.1/24 dev wan; ip -n R link set wan up; ip -n I addr add 9.9.9.9/24 dev e0; ip -n I link set e0 up; ip -n I link set lo up; ip -n I route add default via 9.9.9.1
i=1; for c in A B C D; do ip netns add $c; ip link add p$c netns R type veth peer name e0 netns $c; ip -n R link set p$c master br-lan up; ip -n $c link set e0 address 02:00:00:00:00:0$i; ip -n $c addr add 192.168.11.10$i/24 dev e0; ip -n $c link set e0 up; ip -n $c link set lo up; ip -n $c route add default via 192.168.11.1; i=$((i+1)); done
ip netns exec R sysctl -qw net.ipv4.ip_forward=1
