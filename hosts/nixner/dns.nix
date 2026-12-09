{systemArgs, ...}: let
  inherit (systemArgs) ipv4;

  # Hurricane Electric free secondary DNS (slave.dns.he.net)
  heSlaveIpv4 = "216.218.133.2";

  commonNs = ''
    @               IN  NS      ns1.niveri.dev.
                    IN  NS      ns2.he.net.
                    IN  NS      ns3.he.net.
                    IN  NS      ns4.he.net.
                    IN  NS      ns5.he.net.
  '';
in {
  configured.server.services.bind = {
    enable = true;
    ipv4Only = true;
    defaultSlaves = [heSlaveIpv4];

    zones = {
      "niveri.dev".text = ''
        $ORIGIN niveri.dev.
        $TTL    1h
        @               IN  SOA     ns1.niveri.dev. hostmaster.niveri.dev. (
                                      2026121001 ; Serial (YYYYMMDDNN)
                                      3h         ; Refresh
                                      1h         ; Retry
                                      1w         ; Expire
                                      1h)        ; Negative Cache TTL
        ${commonNs}

        ; Glue / server host records
        ns1             IN  A       ${ipv4}
        nixner          IN  A       ${ipv4}

        ; Google site verification
        @               IN  TXT     "google-site-verification=D-lnbFdtT250DqBO99hnS1fN3vDOXKvtTB42F9iGOE4"

        ; Hosted on nixner
        @               IN  A       ${ipv4}
        marius          IN  A       ${ipv4}
        *               IN  A       ${ipv4}
      '';

      "niveri.de".text = ''
        $ORIGIN niveri.de.
        $TTL    1h
        @               IN  SOA     ns1.niveri.dev. hostmaster.niveri.de. (
                                      2026120901 ; Serial (YYYYMMDDNN)
                                      3h         ; Refresh
                                      1h         ; Retry
                                      1w         ; Expire
                                      1h)        ; Negative Cache TTL
        ${commonNs}

        @               IN  A       ${ipv4}
        *               IN  A       ${ipv4}
      '';

      "josis.art".text = ''
        $ORIGIN josis.art.
        $TTL    1h
        @               IN  SOA     ns1.niveri.dev. hostmaster.josis.art. (
                                      2026121001 ; Serial (YYYYMMDDNN)
                                      3h         ; Refresh
                                      1h         ; Retry
                                      1w         ; Expire
                                      1h)        ; Negative Cache TTL
        ${commonNs}

        ; Hosted on nixner
        @               IN  A       ${ipv4}
        www             IN  A       ${ipv4}
      '';
    };
  };
}
