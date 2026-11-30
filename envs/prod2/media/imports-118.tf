# 1.1.8 (2026-11-30): the DNS swap of stream.gkoi.com was submitted by hand (tools/gkoi-one-ingest-dns-swap, change
# C0184696WSNH70OR5KVU, INSYNC ~15:06Z): the plain A record → four latency records. These import blocks adopt the four
# records the batch created (the runner runs only plan / apply, so `terraform import` is done this way). The old plain
# record (module.box_usw2[0].aws_route53_record.live["stream.gkoi.com"]) no longer exists, so the refresh drops it from
# state. Safe to delete this file after the apply (an import block of a resource already in state is a no-op).
import {
  to = module.box_apne1[0].aws_route53_record.auto[0]
  id = "Z07245612XI342WI698UZ_stream.gkoi.com_A_apne1"
}
import {
  to = module.box_euc1[0].aws_route53_record.auto[0]
  id = "Z07245612XI342WI698UZ_stream.gkoi.com_A_euc1"
}
import {
  to = module.box_use1[0].aws_route53_record.auto[0]
  id = "Z07245612XI342WI698UZ_stream.gkoi.com_A_use1"
}
import {
  to = module.box_usw2[0].aws_route53_record.auto[0]
  id = "Z07245612XI342WI698UZ_stream.gkoi.com_A_usw2"
}
