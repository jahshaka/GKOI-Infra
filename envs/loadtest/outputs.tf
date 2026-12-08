# run.sh reads these (tf.sh output -json): the addresses, the image and the engine commit it pushes pool.yml from.
output "run" {
  value = {
    region          = var.region
    az              = local.az
    ssh_user        = "ubuntu"
    media_public_ip = aws_instance.media.public_ip
    media_private   = aws_instance.media.private_ip
    load_public_ip  = aws_instance.load.public_ip
    load_private    = aws_instance.load.private_ip
    media_type      = var.media_instance_type
    load_type       = var.load_instance_type
    pool_count      = var.pool_count
    mediamtx_image  = local.mtx_image
    engine_commit   = local.release.commit
    engine_tag      = local.release.tag
    instance_ids    = [aws_instance.media.id, aws_instance.load.id]
  }
}

output "vpc_id" {
  value = aws_vpc.this.id
}
