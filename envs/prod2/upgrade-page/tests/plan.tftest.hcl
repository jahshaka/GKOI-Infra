# Offline checks of the upgrade-page stack (mock AWS provider: no AWS call, no state). From the repo root:
#   docker run --rm --cpuset-cpus=2-31 --entrypoint sh -v "$PWD":/w -w /w/envs/prod2/upgrade-page hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test'
# The function's LOGIC is tested in tests/function.test.mjs (node); this pins the wiring: the rendered code, the store
# association, the seed key, and a bucket only the two site distributions can read.

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_cloudfront_key_value_store" {
    defaults = { arn = "arn:aws:cloudfront::127214190346:key-value-store/0a1b2c3d-0000-4000-8000-000000000001" }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::gkoi-prod2-upgrade-page", id = "gkoi-prod2-upgrade-page" }
  }
}

run "everything_is_a_create_and_wired" {
  command = apply

  assert {
    condition     = aws_cloudfront_function.upgrade.runtime == "cloudfront-js-2.0" && aws_cloudfront_function.upgrade.publish
    error_message = "the function must be cloudfront-js-2.0 and published (only a LIVE function can be associated)"
  }
  assert {
    condition     = aws_cloudfront_function.upgrade.key_value_store_associations == toset([aws_cloudfront_key_value_store.upgrade.arn])
    error_message = "the function must read exactly the gkoi-upgrade store"
  }
  assert {
    condition = (
      strcontains(aws_cloudfront_function.upgrade.code, "cf.kvs('0a1b2c3d-0000-4000-8000-000000000001')")
      && !strcontains(aws_cloudfront_function.upgrade.code, "__KVS_ID__")
      && !strcontains(aws_cloudfront_function.upgrade.code, "__PAGE_HTML__")
      && strcontains(aws_cloudfront_function.upgrade.code, "Down for maintenance")
      && length(aws_cloudfront_function.upgrade.code) <= 10240
    )
    error_message = "the function code must have the store id and the page put in, and fit in 10 KB"
  }
  assert {
    condition     = aws_cloudfrontkeyvaluestore_key.mode.key == "mode" && aws_cloudfrontkeyvaluestore_key.mode.value == "off"
    error_message = "the store is seeded with mode = off"
  }
  assert {
    condition     = aws_cloudfront_key_value_store.upgrade.name == "gkoi-upgrade" && aws_cloudfront_function.upgrade.name == "gkoi-upgrade"
    error_message = "tools/gkoi-upgrade-page finds the store by the name gkoi-upgrade"
  }
  assert {
    condition = (
      aws_s3_bucket_public_access_block.page.block_public_acls && aws_s3_bucket_public_access_block.page.block_public_policy
      && aws_s3_bucket_public_access_block.page.ignore_public_acls && aws_s3_bucket_public_access_block.page.restrict_public_buckets
    )
    error_message = "the bucket is private"
  }
  assert {
    condition     = aws_s3_object.page.key == "_upgrade/index.html" && aws_s3_object.page.content == file("page.html")
    error_message = "the safety net's object is page.html as it is in the repo (no clock)"
  }
  assert {
    condition = toset(local.distribution_arns) == toset([
      "arn:aws:cloudfront::127214190346:distribution/E32GUUVFJFZWS7",
      "arn:aws:cloudfront::127214190346:distribution/E28154TBILFIGK",
    ])
    error_message = "only www and labs may read the bucket"
  }
  assert {
    condition     = aws_cloudfront_origin_access_control.page.origin_access_control_origin_type == "s3" && aws_cloudfront_origin_access_control.page.signing_behavior == "always"
    error_message = "the bucket is read through an OAC that always signs"
  }
}
