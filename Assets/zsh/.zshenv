builtin typeset _termy_integration="${${(%):-%x}:A:h}/termy.zsh"
builtin unset ZDOTDIR
{
  [[ ! -r "$HOME/.zshenv" ]] || builtin source -- "$HOME/.zshenv"
} always {
  [[ ! -o interactive || ! -r "$_termy_integration" ]] || builtin source -- "$_termy_integration"
  builtin unset _termy_integration
}
