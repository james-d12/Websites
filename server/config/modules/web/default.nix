{
  imports = [
    ./website-static.nix
    ./website-proxy.nix
  ];

  services.httpd = {
    extraModules = [
      "remoteip"
    ];

    extraConfig = ''
      ServerTokens Prod
      ServerSignature Off
      SSLStrictSNIVHostCheck on

      <IfModule mod_remoteip.c>
        RemoteIPHeader CF-Connecting-IP
        # Cloudflare IPv4 ranges (https://www.cloudflare.com/ips-v4)
        RemoteIPTrustedProxy 173.245.48.0/20
        RemoteIPTrustedProxy 103.21.244.0/22
        RemoteIPTrustedProxy 103.22.200.0/22
        RemoteIPTrustedProxy 103.31.4.0/22
        RemoteIPTrustedProxy 141.101.64.0/18
        RemoteIPTrustedProxy 108.162.192.0/18
        RemoteIPTrustedProxy 190.93.240.0/20
        RemoteIPTrustedProxy 188.114.96.0/20
        RemoteIPTrustedProxy 197.234.240.0/22
        RemoteIPTrustedProxy 198.41.128.0/17
        RemoteIPTrustedProxy 162.158.0.0/15
        RemoteIPTrustedProxy 104.16.0.0/13
        RemoteIPTrustedProxy 104.24.0.0/14
        RemoteIPTrustedProxy 172.64.0.0/13
        RemoteIPTrustedProxy 131.0.72.0/22
        # Cloudflare IPv6 ranges (https://www.cloudflare.com/ips-v6)
        RemoteIPTrustedProxy 2400:cb00::/32
        RemoteIPTrustedProxy 2606:4700::/32
        RemoteIPTrustedProxy 2803:f800::/32
        RemoteIPTrustedProxy 2405:b500::/32
        RemoteIPTrustedProxy 2405:8100::/32
        RemoteIPTrustedProxy 2a06:98c0::/29
        RemoteIPTrustedProxy 2c0f:f248::/32
      </IfModule>
    '';

    # Catch-all default vhost so bare-IP / unmatched-Host HTTP requests are rejected
    virtualHosts."000-default" = {
      documentRoot = "/var/empty";
      extraConfig = ''
        <Location />
          Require all denied
        </Location>
      '';
    };
  };

  websites = {
    enable = true;
    email = "james_d02@protonmail.com";

    sites = [
      {
        name = "blackcattattoos.co.uk";
        provider = "cloudflare";
        documentRoot = "/var/www/blackcattattoos.co.uk";
        serverAliases = [
          "www.blackcattattoos.co.uk"
        ];
        isStaging = false;
        errorDocument = "/404.html";
      }
      {
        name = "staging.blackcattattoos.co.uk";
        provider = "cloudflare";
        documentRoot = "/var/www/staging.blackcattattoos.co.uk";
        serverAliases = [ ];
        isStaging = true;
        errorDocument = "/404.html";
      }
      {
        name = "stcatherinesgroup.com";
        provider = "cloudflare";
        documentRoot = "/var/www/stcatherinesgroup.com";
        serverAliases = [
          "www.stcatherinesgroup.com"
        ];
        isStaging = false;
      }
      {
        name = "staging.stcatherinesgroup.com";
        provider = "cloudflare";
        documentRoot = "/var/www/staging.stcatherinesgroup.com";
        serverAliases = [ ];
        isStaging = true;
      }
      {
        name = "thecontourclinicrichmond.co.uk";
        provider = "cloudflare";
        documentRoot = "/var/www/thecontourclinicrichmond.co.uk";
        serverAliases = [
          "www.thecontourclinicrichmond.co.uk"
        ];
        isStaging = false;
      }
      {
        name = "staging.thecontourclinicrichmond.co.uk";
        provider = "cloudflare";
        documentRoot = "/var/www/staging.thecontourclinicrichmond.co.uk";
        serverAliases = [ ];
        isStaging = true;
      }
      {
        name = "jamesdurban.com";
        provider = "cloudflare";
        documentRoot = "/var/www/jamesdurban.com";
        serverAliases = [
          "www.jamesdurban.com"
        ];
        isStaging = false;
      }
      {
        name = "staging.jamesdurban.com";
        provider = "cloudflare";
        documentRoot = "/var/www/staging.jamesdurban.com";
        serverAliases = [ ];
        isStaging = true;
      }
      {
        name = "orchitect.net";
        provider = "cloudflare";
        documentRoot = "/var/www/orchitect.net";
        serverAliases = [
          "www.orchitect.net"
        ];
        isStaging = false;
      }
      {
        name = "staging.orchitect.net";
        provider = "cloudflare";
        documentRoot = "/var/www/staging.orchitect.net";
        serverAliases = [ ];
        isStaging = true;
      }
    ];
  };

  websitesProxy = {
    enable = true;
    email = "james_d02@protonmail.com";

    sites = [
      {
        name = "cms.blackcattattoos.co.uk";
        provider = "cloudflare";
        proxyTo = "http://127.0.0.1:8055/";
      }
    ];
  };
}
