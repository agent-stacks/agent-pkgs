# drop_launch_args <args...> sets agent_args to the agent's arguments
# without the --plugin-dir and --settings that agent-stacks launch put
# in front of the user's. They name files in the host launch's own
# folder, <config>/launch/claude/<pid>, which are the host's, not the
# sandbox's: the launch inside stages its own. Launch marks no boundary
# between its arguments and the user's, so the path decides: the
# leading run is dropped while each path has that shape. A user's
# argument stays unless it also names a file in such a folder.
drop_launch_args() {
  local dir='^/(.*/)?launch/claude/[0-9]+/' plugin='plugins/[^/]+$'
  while [ $# -gt 0 ]; do
    case $1 in
      --plugin-dir=*) [[ ${1#--plugin-dir=} =~ $dir$plugin ]] || break; shift ;;
      --plugin-dir) [[ ${2-} =~ $dir$plugin ]] || break; shift 2 ;;
      --settings) [[ ${2-} =~ ${dir}settings\.json$ ]] || break; shift 2 ;;
      *) break ;;
    esac
  done
  agent_args=("$@")
}
