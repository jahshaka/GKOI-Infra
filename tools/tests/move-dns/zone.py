"""The gkoi.com zone as Route 53 lists it (names and kinds: docs/AWS-INFRASTRUCTURE-MANUAL.md "DNS" and the Virginia preflight
§9; ids and addresses are made up), 90 records. Two of the nine carry no `dualstack.` prefix, as PROD's do."""
import json

OLD, NEW = "gkoi-prod2-alb-111.us-west-2.elb.amazonaws.com", "gkoi-prod2-alb-222.us-east-1.elb.amazonaws.com"
OLD_ZONE, NEW_ZONE, CF_ZONE = "Z1H1FL5HABSF5", "Z35SXDOTRQ7X7K", "Z2FDTNDATAQYW2"
R = []


def alias(name, target, zone, kind="A", health=False):
    R.append({"Name": name + ".", "Type": kind, "AliasTarget": {"HostedZoneId": zone, "DNSName": target + ".", "EvaluateTargetHealth": health}})


def plain(name, kind, value, ttl=300, **more):
    R.append({"Name": name + ".", "Type": kind, "TTL": ttl, "ResourceRecords": [{"Value": v} for v in value.split("|")], **more})


Z = "gkoi.com"
alias(Z, "dualstack." + OLD, OLD_ZONE)
plain(Z, "MX", "1 smtp.google.com.")
plain(Z, "NS", "ns-1.awsdns-01.com.|ns-2.awsdns-02.net.", 172800)
plain(Z, "SOA", "ns-1.awsdns-01.com. awsdns-hostmaster.amazon.com. 1 7200 900 1209600 86400", 900)
plain(Z, "TXT", '"google-site-verification=x"')
plain(f"dc-abc._spfm.{Z}", "TXT", '"v=spf1 include:_spf.google.com ~all"')
for n in ("engine", "files", "origin-www", "origin-cdn", "origin-labs", "origin-live"):
    alias(f"{n}.{Z}", "dualstack." + OLD, OLD_ZONE, health=n == "engine")
for n in ("stats-origin", "stats-admin"):
    alias(f"{n}.{Z}", OLD, OLD_ZONE)
for n in ("www", "labs", "cdn", "install", "live", "stats", "dl", "vod", "dev-cdn"):
    alias(f"{n}.{Z}", f"d{n}123.cloudfront.net", CF_ZONE)
plain(f"labs.{Z}", "HTTPS", '1 . alpn="h2,h3"')
plain(f"ipfs.{Z}", "CNAME", "gkoi.mypinata.cloud")
for i, k in enumerate(("usw2", "euc1", "use1", "apne1", "apse1")):
    plain(f"stream.{Z}", "A", f"203.0.113.{i}", 60, SetIdentifier=k, Region="us-west-2", HealthCheckId=f"hc-{k}")
    for n in ("stream", "origin-live"):
        plain(f"{n}-{k}.{Z}", "A", f"203.0.113.{i}", 60)
        plain(f"{n}-{k}-p2.{Z}", "A", f"203.0.113.{i}", 60)
    for n in ("game", "gw"):
        plain(f"{n}-{k}.{Z}", "A", f"198.51.100.{i}")
        plain(f"{n}-{k}-p2.{Z}", "A", f"198.51.100.{i}")
for i, n in enumerate(("engine", "files", "www", "origin-www", "origin-cdn", "origin-labs", "origin-live", "stats", "stats-origin", "stats-admin", "dl", "vod", "")):
    plain(f"_{i:032x}.{n + '.' if n else ''}{Z}", "CNAME", f"_{i:032x}.acm-validations.aws.")
i = 0
while len(R) < 90:
    plain(f"_acme-challenge.spare-{i}.{Z}", "TXT", '"x"', 60)
    i += 1
print(json.dumps({"ResourceRecordSets": R}))
