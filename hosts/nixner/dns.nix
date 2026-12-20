{systemArgs, ...}: let
  inherit (systemArgs) ipv4;
  brainixIpv4 = "35.210.98.131";

  # Hurricane Electric free secondary DNS:
  # - ns1.he.net (216.218.130.2) receives DNS NOTIFY
  # - slave.dns.he.net (216.218.133.2) pulls AXFR
  heNotifyIpv4 = "216.218.130.2";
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
    defaultSlaves = [heNotifyIpv4 heSlaveIpv4];
    defaultNotifyTargets = [heNotifyIpv4];

    zones = {
      "niveri.dev".text = ''
        $ORIGIN niveri.dev.
        $TTL    1h
        @               IN  SOA     ns1.niveri.dev. hostmaster.niveri.dev. (
                                      2026122001 ; Serial (YYYYMMDDNN)
                                      15m        ; Refresh
                                      5m         ; Retry
                                      1w         ; Expire
                                      1h)        ; Negative Cache TTL
        ${commonNs}

        ; Glue / server host records
        ns1             IN  A       ${ipv4}
        nixner          IN  A       ${ipv4}

        ; Dedicated hey-computer server (brainix)
        brainix         IN  A       ${brainixIpv4}
        hc              IN  A       ${brainixIpv4}
        api.hc          IN  A       ${brainixIpv4}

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
                                      2026121003 ; Serial (YYYYMMDDNN)
                                      15m        ; Refresh
                                      5m         ; Retry
                                      1w         ; Expire
                                      1h)        ; Negative Cache TTL
        ${commonNs}

        ; Google site verification
        @               IN  TXT     "google-site-verification=A0QiLoC-98NAwvsVrVtETfk4HBbieZ8Ch7veO3tyLWk"

        ; Hosted on nixner
        @               IN  A       ${ipv4}
        www             IN  A       ${ipv4}
      '';
    };
  };
}
