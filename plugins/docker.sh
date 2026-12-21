# Docker container control. Definition-only plugin. It runs as the invoking
# user: authorization belongs to a root-owned sudoers rule (see README).
# sudo -n fails instead of waiting for a password/tty.

docker_stop() {
    local c=${1:?usage: docker_stop CONTAINER} docker
    [[ $c =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || die "docker_stop: invalid container: $c"
    docker=$(command -v docker) || die "docker_stop: docker not found"
    command -v sudo >/dev/null || die "docker_stop: sudo not found"
    log "docker stop $c"
    sudo -n "$docker" stop "$c" || die "docker_stop: failed: $c"
}

docker_start() {
    local c=${1:?usage: docker_start CONTAINER} docker
    [[ $c =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || die "docker_start: invalid container: $c"
    docker=$(command -v docker) || die "docker_start: docker not found"
    command -v sudo >/dev/null || die "docker_start: sudo not found"
    log "docker start $c"
    sudo -n "$docker" start "$c" || die "docker_start: failed: $c"
}
