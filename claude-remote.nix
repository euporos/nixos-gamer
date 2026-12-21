{ pkgs, claude-code-nix, ... }:

# Always-on Claude Code Remote Control server: start/drive sessions on the box
# from claude.ai/code or the Claude app (they show up under the box's hostname).
#
# `claude remote-control` runs in ~/dev (trusted, parent of all project
# clones) in the default same-dir spawn mode: one session is pre-created,
# more can be opened from claude.ai; each one can cd into any repo.
#
# It lives in tmux on its OWN socket (-L claude-rc) so it has a TTY and can be
# inspected locally — `tmux -L claude-rc attach` (detach: C-b d) — without
# sharing a tmux server (and thus a cgroup) with the handoff/overnight
# sessions on the default socket: stopping this unit kills only its own.
# A loop inside restarts claude if it exits (network loss, update, crash);
# Restart= covers the tmux server itself dying.
#
# restartIfChanged = false: a deploy must not kill sessions that might be
# running the deploy. After changing this unit, restart it by hand:
# `systemctl restart claude-remote`.
#
# Needs the per-machine login in ~/.claude (run `claude` once and log in).

let
  claude = claude-code-nix.packages.${pkgs.stdenv.hostPlatform.system}.default;
  tmux = "${pkgs.tmux}/bin/tmux -L claude-rc";
  loop = pkgs.writeShellScript "claude-remote-loop" ''
    cd /home/phylax/dev
    while true; do
      ${claude}/bin/claude remote-control
      echo "claude remote-control exited ($?), restarting in 15s…"
      sleep 15
    done
  '';
in
{
  systemd.services.claude-remote = {
    description = "Claude Code Remote Control server (~/dev)";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    restartIfChanged = false;
    serviceConfig = {
      Type = "forking";
      User = "phylax";
      Group = "users";
      WorkingDirectory = "/home/phylax/dev";
      # Login shell, so the session gets the full NixOS PATH, direnv etc.
      ExecStart = "${tmux} new-session -d -s rc ${pkgs.bashInteractive}/bin/bash -lc ${loop}";
      ExecStop = "${tmux} kill-server";
      Restart = "on-failure";
      RestartSec = 30;
    };
  };
}
