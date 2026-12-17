# drop_launch_args <plugins|plugins+settings> <args...> sets agent_args
# to the agent's arguments without the --plugin-dir, and with
# plugins+settings the --settings, that agent-stacks launch put in front
# of the user's. They name files in the host launch's own folder,
# <config>/launch/claude/<pid>, which are the host's, not the
# sandbox's: a launch inside, where there is one, stages its own.
# Launch marks no boundary between its arguments and the user's, so the
# path decides: the leading run of such arguments, in any order, is
# taken as launch's, and the first other argument ends it; with plugins,
# a --settings in it is kept. A user's own arguments of those shapes in
# that run are taken as launch's too. Only the spaced --settings <path>
# is matched, as launch passes no other form.
drop_launch_args() {
  local what=$1 dir='^/(.*/)?launch/claude/[0-9]+/' plugin='plugins/[^/]+$' launch_settings=()
  case $what in
    plugins | plugins+settings) ;;
    *)
      echo "drop_launch_args: unknown mode '$what': give plugins or plugins+settings" >&2
      return 2
      ;;
  esac
  shift
  while [ $# -gt 0 ]; do
    case $1 in
      --plugin-dir=*) [[ ${1#--plugin-dir=} =~ $dir$plugin ]] || break; shift ;;
      --plugin-dir) [[ ${2-} =~ $dir$plugin ]] || break; shift 2 ;;
      --settings)
        [[ ${2-} =~ ${dir}settings\.json$ ]] || break
        [ "$what" = plugins+settings ] || launch_settings+=("$1" "$2")
        shift 2
        ;;
      *) break ;;
    esac
  done
  agent_args=("${launch_settings[@]}" "$@")
}
