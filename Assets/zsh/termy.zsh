_termy_precmd() {
  builtin local last=$?
  if [[ -n "${_termy_started-}" ]]; then
    builtin printf '\e]133;D;%s\a' "$last"
    (( SECONDS - _termy_started < 10 )) || builtin printf '\e]9;Command finished\a'
  fi
  builtin unset _termy_started
  if [[ "${precmd_functions[-1]}" != _termy_precmd ]]; then
    precmd_functions=(${precmd_functions:#_termy_precmd} _termy_precmd)
  fi
  builtin local open=$'%{\e]133;A;cl=line\a%}' close=$'%{\e]133;B\a%}'
  [[ "$PS1" == *"$open"* ]] || PS1="$open$PS1"
  [[ "$PS1" == *"$close"* ]] || PS1="$PS1$close"
}

_termy_preexec() {
  builtin typeset -g _termy_started=$SECONDS
  builtin printf '\e]133;C\a'
}

builtin typeset -ga precmd_functions preexec_functions
precmd_functions+=(_termy_precmd)
preexec_functions+=(_termy_preexec)
