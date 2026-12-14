# Shared by agent-sandbox-k8s and agent-sandbox-apple, which run
# `flox-agent launch` again inside the sandbox with the agent's
# arguments.
#
# drop_launch_args <args...> sets agent_args to the arguments without
# the ones the host's launch put in front of the user's: a
# --plugin-dir for each plugin it staged, and the --settings file it
# wrote. Both name files in the host launch's own folder,
# <config>/launch/claude/<pid>, which the sandbox cannot use; the
# launch inside stages its own. Only that leading run is dropped, and
# only while each path is in such a folder, so a --plugin-dir or
# --settings the user passed stays.
drop_launch_args() {
  local dir='^/(.*/)?launch/claude/[0-9]+/' plugin='plugins/[^/]+$' value file n
  agent_args=("$@")
  while [ ${#agent_args[@]} -gt 0 ]; do
    case ${agent_args[0]} in
      --plugin-dir=*) value=${agent_args[0]#--plugin-dir=} file=$plugin n=1 ;;
      --plugin-dir) value=${agent_args[1]-} file=$plugin n=2 ;;
      --settings) value=${agent_args[1]-} file='settings\.json$' n=2 ;;
      *) return 0 ;;
    esac
    [[ $value =~ $dir$file ]] || return 0
    agent_args=("${agent_args[@]:n}")
  done
}
