# Generic postgres dump. The plugin knows only pg_dump; where postgres runs
# is the profile's business, expressed as a command PREFIX:
#   empty PREFIX            -> local host
#   "docker exec -u u C"    -> inside container C
#   "ssh host"              -> remote host
# Secrets never on the command line: use .pgpass (capture logs the command).

dump_pg() {    # dump_pg DST DB [PREFIX]
    local dst=$1 db=$2 pre=${3:-}
    capture "$dst" "$pre pg_dump -Fc --no-owner --no-acl -d $db"
}
