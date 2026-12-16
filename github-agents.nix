{ pkgs, lib, ... }:

# GitHub access for Claude sessions running detached on the box (handoffs,
# overnighters), so they can push their own branch and keep a draft PR as
# the record of what they are doing ("draft" = in development, "ready" =
# done by the session's own account).
#
# Credential: a fine-grained personal access token ("gamer-nixos agents",
# Contents + Pull requests read/write, a selected set of euporos repos),
# stored by `gh auth login --with-token` in ~/.config/gh/hosts.yml. It is
# NOT in this repo and not in sops: it is per-machine state, set up once by
# hand (see CLAUDE.md). Detached tmux has no forwarded ssh agent and the
# box's own ssh key is not registered on GitHub, so everything goes over
# https with gh as the credential helper; the remotes stay `git@github.com:`
# URLs and are rewritten here.
#
# Branch protection would be the proper guard against an agent pushing to
# the default branch, but GitHub Free offers it for public repos only, and
# most of these are private. Instead a global pre-push hook refuses pushes
# to the remote's default branch (and main/master). `--no-verify` bypasses
# it deliberately: it guards against accidents, not against intent.
#
# core.hooksPath replaces .git/hooks for every repo, so each standard hook
# name in the hooks dir chains to the repo's own .git/hooks/<name>, if any.

let
  ghHelper = "!${pkgs.gh}/bin/gh auth git-credential";

  guard = pkgs.writeShellScript "pre-push-guard" ''
    # pre-push gets: <remote name> <remote url>; stdin: one line per ref.
    remote="$1"
    default="$(git symbolic-ref --quiet --short "refs/remotes/$remote/HEAD" 2>/dev/null)"
    default="''${default#"$remote"/}"
    status=0
    while read -r _lref _lsha rref _rsha; do
      b="''${rref#refs/heads/}"
      if [ "$b" = main ] || [ "$b" = master ] || { [ -n "$default" ] && [ "$b" = "$default" ]; }; then
        echo "pre-push guard: refusing to push to '$b' on $remote (default/protected branch)." >&2
        echo "Push a feature branch and open a PR. A human who means it: git push --no-verify" >&2
        status=1
      fi
    done
    exit $status
  '';

  # Run the repo's own hook (core.hooksPath hides .git/hooks), passing stdin.
  chain = pkgs.writeShellScript "hook-chain" ''
    name="$(basename "$0")"
    own="$(git rev-parse --git-common-dir)/hooks/$name"
    if [ "$name" = pre-push ]; then
      input="$(cat)"
      printf '%s\n' "$input" | ${guard} "$@" || exit 1
      [ -x "$own" ] && { printf '%s\n' "$input" | "$own" "$@"; exit; }
      exit 0
    fi
    [ -x "$own" ] && exec "$own" "$@"
    exit 0
  '';

  hookNames = [
    "applypatch-msg" "pre-applypatch" "post-applypatch" "pre-commit"
    "pre-merge-commit" "prepare-commit-msg" "commit-msg" "post-commit"
    "pre-rebase" "post-checkout" "post-merge" "pre-push" "post-rewrite"
    "push-to-checkout"
  ];

  hooksDir = pkgs.runCommand "git-global-hooks" { } (''
    mkdir -p $out
  '' + lib.concatMapStrings (n: "ln -s ${chain} $out/${n}\n") hookNames);
in
{
  programs.git.config = {
    credential."https://github.com".helper = [ "" ghHelper ];
    credential."https://gist.github.com".helper = [ "" ghHelper ];
    url."https://github.com/".insteadOf = [ "git@github.com:" "ssh://git@github.com/" ];
    core.hooksPath = "${hooksDir}";
  };
}
