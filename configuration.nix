{ config, pkgs, ... }:

let
  # CIFS mount of a NAS share with the laptop's options (see the storage section).
  laptopStyleShare = share: {
    device = "//192.168.85.50/${share}";
    fsType = "cifs";
    options = [
      "nofail" "_netdev" "hard" "nohandlecache" "noauto"
      "x-systemd.automount"
      "x-systemd.idle-timeout=600"
      "x-systemd.device-timeout=30s"
      "x-systemd.mount-timeout=30s"
      "credentials=${config.sops.secrets."smb-secrets".path}"
      "uid=1000" "gid=100"
      "cache=loose" "actimeo=60"
      "nounix" "noserverino" "nodfs" "vers=3.0"
      "nosharesock" "resilienthandles" "handletimeout=30000"
    ];
  };

  # abcde expands these itself at rip time, so the $-refs have to survive both
  # Nix and the shell that sources the config. Double-quoted Nix strings here
  # (plain \$ escape); single-quoted in the config below, inside a quoted
  # heredoc, so neither the build shell nor the sourcing shell expands them.
  outFmt   = "\${ARTISTFILE}/\${ALBUMFILE}/\${TRACKNUM}.\${TRACKFILE}";
  vaOutFmt = "Various-\${ALBUMFILE}/\${TRACKNUM}.\${ARTISTFILE}-\${TRACKFILE}";

  # NOT /etc/abcde.conf. nixpkgs substitutes abcde's sysconfdir with the
  # package's OWN store directory, so the script sources
  # <abcde-store-path>/etc/abcde.conf and never looks at /etc at all — an
  # environment.etc entry here is silently ignored and you get the upstream
  # defaults (ogg into $HOME). Overriding the package's copy is therefore the
  # only way to set system-wide defaults, and it keeps the intended precedence:
  # the script sources this first, then ~/.abcde.conf, so a user can still
  # override any of it per-user.
  abcdeConfigured = pkgs.abcde.overrideAttrs (old: {
    # abcde maps an unrecognised/absent genre to ID3 id 255, but 255 is not a
    # valid ID3v1 genre — it is abcde's private "unknown" marker. eyeD3 0.9
    # (the tagger for the default ID3TAGV=id3v2.4) validates the id and dies
    # with GenreException, so EVERY track's tag step fails on any disc that is
    # not in MusicBrainz. That is not a cosmetic failure: tagging sits before
    # `move` in abcde's action chain, so the rip never leaves the temp dir and
    # nothing reaches OUTPUTDIR. Map the unknown case to 12 ("Other"), a real
    # genre id, instead. Preferred over switching to ID3TAGV=id3v2.3/id3v2,
    # which tolerates 255 but writes latin1 tags rather than eyeD3's utf16.
    postPatch = (old.postPatch or "") + ''
      substituteInPlace abcde --replace-fail 'id=255' 'id=12'
    '';
    postInstall = (old.postInstall or "") + ''
      cat > $out/etc/abcde.conf <<'ABCDECONF'
      # MP3 out. abcde's own default is ogg/vorbis, and OUTPUTTYPE is what
      # switches it; MP3ENCODERSYNTAX picks the encoder binary (lame).
      OUTPUTTYPE=mp3
      MP3ENCODERSYNTAX=lame
      # -V 2 is LAME's variable-bitrate ~190kbps setting — transparent for
      # almost all material and smaller than a fixed 320. Use -b 320 for CBR.
      LAMEOPTS='-V 2'

      # Where finished albums land. On the NAS so a rip is immediately
      # reachable from every machine, like the transcription archive.
      OUTPUTDIR=/media/NAS/Netspace/music

      # Intermediate WAVs must NOT go to OUTPUTDIR: abcde rips to WAV first and
      # encodes afterwards, so leaving this unset would push ~600MB per disc
      # over CIFS and read it straight back. Keep the scratch on the local SSD.
      # (Unset, abcde uses $HOME — which is what the first rip here did.)
      WAVOUTPUTDIR=/var/tmp/abcde

      # Tag lookup. The freedb servers abcde historically defaulted to have been
      # dead for years; musicbrainz is the live database. A disc that is not in
      # it still rips, but lands under Unknown Artist/Unknown Album.
      CDDBMETHOD=musicbrainz

      # <Artist>/<Album>/<NN.Track>.mp3, and the same for compilations except
      # the per-track artist is kept (VA discs otherwise collapse to one artist).
      OUTPUTFORMAT='${outFmt}'
      VAOUTPUTFORMAT='${vaOutFmt}'
      # Zero-pad track numbers so 2 sorts before 10 in players and file browsers.
      PADTRACKS=y

      # Encode while the next track is still being read, and use both spare cores.
      MAXPROCS=3
      EJECTCD=y
      ABCDECONF
    '';
  });
in

{
  imports = [
    ./hardware-configuration.nix
    ./nvidia.nix
    ./disk-spindown.nix
    ./whisper.nix
    ./summarize.nix
    ./local-llm.nix
    ./openbin.nix
    ./comfyui.nix
    ./resilience.nix
    ./sops.nix
    ./github-agents.nix
    ./immich.nix   # trial, nas-migration phase 1
  ];

  # --- Boot -----------------------------------------------------------------
  # UEFI + GRUB. canTouchEfiVariables is true because this box has a real,
  # writable EFI NVRAM (creates the GRUB boot entry on install).
  #
  # Why GRUB and not systemd-boot: the ESP is a Windows-created 96MB partition
  # shared with the Microsoft bootloader (~27MB). systemd-boot (Boot Loader
  # Spec) must copy the kernel (13MB) + initrd (~25MB) ONTO the ESP per
  # generation, so two *differing* generations (77MB) + Windows (27MB) overflow
  # 96MB → ENOSPC mid-deploy on the next kernel bump. GRUB instead reads the
  # kernel/initrd straight from /nix/store on the ext4 root and puts only a
  # small stub on the ESP — the per-generation growth vanishes and the 96MB
  # ceiling is gone. This mirrors the euporos laptop (identical Windows-first
  # 96MB ESP, GRUB, no /boot problem). Migration was done with
  # `nixos-rebuild switch --install-bootloader` after remounting the ESP from
  # /boot to /boot/efi (see hardware-configuration.nix).
  # Headless safety valve: NEVER drop to an interactive emergency/rescue shell
  # on boot. This box lives at 192.168.85.30 and is driven remotely (WoL from the
  # NAS); a failed mount stranding it at a console root-password prompt with no
  # sshd means it's dead until someone walks over with a keyboard. With this off,
  # any boot failure that would have gone to emergency mode instead continues to
  # multi-user.target, so the network and sshd come up and it stays reachable.
  systemd.enableEmergencyMode = false;

  boot.loader.systemd-boot.enable = false;
  boot.loader.efi.canTouchEfiVariables = true;
  boot.loader.efi.efiSysMountPoint = "/boot/efi";
  boot.loader.grub = {
    enable = true;
    efiSupport = true;
    device = "nodev";     # EFI install, no MBR target
    useOSProber = true;   # detect the Windows Boot Manager → GRUB menu entry
  };

  # --- Networking -----------------------------------------------------------
  # LAN box behind the home router: NetworkManager + DHCP (no static config).
  networking.hostName = "nixos-gamer";
  networking.networkmanager.enable = true;

  # Wake-on-LAN on the wired NIC (enp8s0, MAC c8:fe:0f:fd:66:93). The card
  # advertises `Supports Wake-on: pumbg`, so magic-packet ("g") works. This
  # runs `ethtool -s enp8s0 wol g` via a systemd service; NM's default
  # wake-on-lan setting is "preserve", so it does not clobber it. Also requires
  # the firmware "Power On by PCI-E/onboard LAN" setting to be enabled.
  # Remote OS choice: WoL always lands here (NixOS = GRUB default entry);
  # to boot Windows once, `grub-reboot "<Windows entry>" && reboot` (find the
  # exact entry name in /boot/grub/grub.cfg — grub-reboot sets a one-shot via
  # grubenv, reverting to the NixOS default afterward).
  networking.interfaces."enp8s0".wakeOnLan.enable = true;

  networking.firewall = {
    enable = true;
    allowPing = true;
    allowedTCPPorts = [ 22 ];
  };

  # --- Storage: NAS (CIFS) --------------------------------------------------
  # Mount //192.168.85.50/Netspace the same way nas-nixos does (cifs,
  # username=/password= credentials). The credentials file is decrypted from
  # the repo by sops-nix (see sops.nix) to /run/secrets/smb-secrets at
  # activation — no longer hand-placed at /etc/nixos/secrets/smb-secrets. This
  # This share is the SOURCE OF TRUTH for the transcription pipeline, not a
  # delivery target any more: artifacts/transcriptions/<stem>/ holds the source
  # audio, every transcript format (whisper.nix) and the summaries
  # (summarize.nix), and _inbox/ there is a drop point for new audio. Nothing
  # durable is kept on the SSD. Consequence for THIS mount: it is now on the
  # critical path at job time — but still not at boot time, so the resilience
  # options below stay exactly as they were. Both workers probe the share and
  # no-op while it is down, so an outage delays jobs instead of failing them.
  #
  # Deviation from nas-nixos, on purpose: nofail + x-systemd.automount. This box
  # is headless and off most of the time (WoL), so a NAS that is unreachable at
  # boot must never delay or fail the boot — see the boot-resilience rules
  # above. automount mounts the share lazily on first access (when the worker
  # writes a result), never eagerly at boot; nofail keeps a mount failure
  # non-fatal. cifs-utils provides the mount.cifs helper systemd needs.
  #
  # dir_mode=0777/file_mode=0666: permit any local user to read and write, not
  # just the mount-owner uid=1000. Both workers run as root and bypass these
  # masks anyway (the DynamicUser summarizer that originally forced this open is
  # long gone), but nginx serves the archive listings and downloads as user
  # `nginx` and needs the read side. Everything on this SMB share is
  # authenticated as the single credentials account regardless of local user, so
  # these client-side masks are the only gate — open them to the whole box.
  fileSystems."/media/NAS/Netspace" = {
    device = "//192.168.85.50/Netspace";
    fsType = "cifs";
    options = [
      "nofail"
      "x-systemd.automount"
      "x-systemd.idle-timeout=60"
      "x-systemd.device-timeout=30s"
      "x-systemd.mount-timeout=30s"
      "credentials=${config.sops.secrets."smb-secrets".path}"
      "uid=1000"
      "gid=100"
      "dir_mode=0777"
      "file_mode=0666"
    ];
  };

  # The other two NAS shares, mounted exactly as on the laptop (same options,
  # same paths) so that scripts written there run here unchanged, e.g. the
  # family-video DVD encode reading /media/NAS/2/S2/DVDcopy. Same SMB account
  # as Netspace, so they reuse the smb-secrets credentials. Boot-safe like the
  # Netspace mount: noauto + x-systemd.automount + nofail keep the NAS off the
  # boot path. `hard` is the laptop's choice: I/O blocks during a NAS outage
  # instead of failing.
  fileSystems."/media/NAS/2" = laptopStyleShare "NAS2";
  fileSystems."/media/NAS/backup" = laptopStyleShare "NAS_backup";

  # --- Locale / time --------------------------------------------------------
  time.timeZone = "Europe/Berlin";
  i18n.defaultLocale = "en_US.UTF-8";
  i18n.extraLocaleSettings = {
    LC_ADDRESS = "de_DE.UTF-8";
    LC_IDENTIFICATION = "de_DE.UTF-8";
    LC_MEASUREMENT = "de_DE.UTF-8";
    LC_MONETARY = "de_DE.UTF-8";
    LC_NAME = "de_DE.UTF-8";
    LC_NUMERIC = "de_DE.UTF-8";
    LC_PAPER = "de_DE.UTF-8";
    LC_TELEPHONE = "de_DE.UTF-8";
    LC_TIME = "de_DE.UTF-8";
  };

  # German keyboard, on the console and (should X/Wayland ever be added) in X11.
  console.keyMap = "de";
  services.xserver.xkb = {
    layout = "de";
    variant = "";
  };

  # --- Users ----------------------------------------------------------------
  users.users.phylax = {
    isNormalUser = true;
    description = "Phylax";
    # User units (overnight-* runs, overnight-resume.service) must outlive the
    # login session and start at boot, not at first login.
    linger = true;
    # "cdrom" is required to rip: /dev/sr0 is brw-rw---- root:cdrom, so without
    # it abcde/cdparanoia fail with permission denied as a non-root user.
    extraGroups = [ "networkmanager" "wheel" "cdrom" ];
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOUfngoK+AS94LbMt7PaxLkquhHtmpa0YiUdDBkuT1iN services@olivermotz.com"
    ];
  };

  # Root key so `nix run .#deploy` can push the closure and activate over SSH
  # without a sudo password prompt (see README for the one-time bootstrap).
  users.users.root.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOUfngoK+AS94LbMt7PaxLkquhHtmpa0YiUdDBkuT1iN services@olivermotz.com"
    # euporious.gamer power control from the NAS VM: WoL lands here (NixOS), and
    # this key runs `bootctl set-oneshot auto-windows && reboot` (-> Windows) or
    # `systemctl poweroff`. Private half lives on the NAS at
    # /home/phylax/.ssh/gamer_control (euporious runs as phylax).
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIE6fpoC4JQmiyzf9ls9z6aM1o7c4nCU7C/5F9GrAg3nr euporious-gamer-control@nas-nixos"
  ];

  programs.git = {
    enable = true;
    config = {
      user.name = "Oliver Motz";
      user.email = "technical@olivermotz.com";
    };
  };

  # --- SSH ------------------------------------------------------------------
  services.openssh = {
    enable = true;
    settings.PasswordAuthentication = false;
    settings.PermitRootLogin = "prohibit-password";
  };

  # --- Packages -------------------------------------------------------------
  nixpkgs.config.allowUnfree = true;
  environment.systemPackages = with pkgs; [
    git
    vim
    wget
    curl
    tmux
    tree
    htop
    file
    jq
    python3      # on $PATH for ad-hoc scripts / debugging (the summarize worker
                 # runs its own pinned python via an absolute store path, so this
                 # is only for interactive use, not a dependency of any service)
    cifs-utils   # mount.cifs helper for the NAS mount above

    # CD ripping. abcde shells out to these by name, so they must be on $PATH
    # alongside it or a rip dies mid-run with "command not found".
    abcdeConfigured   # abcde + our defaults baked into its own etc/abcde.conf
    cdparanoia   # the ripper abcde drives
    lame         # MP3 encoder
    flac         # for lossless rips (abcde -o flac); its own default is ogg
    eject        # abcde ejects the disc when done
    cdrtools     # cdda2wav / CD-Text fallback readers
  ];

  # abcde does not create WAVOUTPUTDIR itself — a rip aborts on the first track
  # if it is missing. Sticky + world-writable like /var/tmp so any user can rip;
  # the 10d age lets systemd-tmpfiles reap WAVs left behind by an aborted rip.
  systemd.tmpfiles.rules = [
    "d /var/tmp/abcde 1777 root root 10d"
  ];

  # --- Nix ------------------------------------------------------------------
  nix.settings = {
    experimental-features = [ "nix-command" "flakes" ];
    # phylax must be trusted so `nixos-rebuild --target-host` can import the
    # copied closure into the store over SSH.
    trusted-users = [ "root" "phylax" ];
    download-buffer-size = 524288000;
    # Safety net during a build: when free space on /nix/store drops below
    # 20 GB, collect garbage until 60 GB are free.
    min-free = 20 * 1024 * 1024 * 1024;
    max-free = 60 * 1024 * 1024 * 1024;
  };

  # Store retention. 2026-12-15 the 436 GB root ran full: 172 GB of it was
  # unreferenced store paths (build-time dependencies, old dev shells) that
  # nothing ever collected. Old generations are cheap by comparison (57 of them
  # freed 139 MB), so the weekly job keeps the 5 newest for rollback and mainly
  # collects garbage. Not nix.gc with --delete-older-than: the box is deployed
  # in bursts and then left for weeks, so an age cut-off would delete every
  # rollback target.
  systemd.services.nix-retention = {
    description = "Keep the 5 newest system generations, collect Nix garbage";
    path = [ config.nix.package pkgs.util-linux ];
    serviceConfig.Type = "oneshot";
    script = ''
      nix-env -p /nix/var/nix/profiles/system --delete-generations +5
      nix-collect-garbage
      # Drop the deleted generations from the GRUB menu. Only with the ESP
      # mounted: otherwise GRUB installs its stub into the empty /boot/efi
      # directory on the root fs (see CLAUDE.md, "degraded").
      if mountpoint -q /boot/efi; then
        /nix/var/nix/profiles/system/bin/switch-to-configuration boot
      fi
    '';
  };
  systemd.timers.nix-retention = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "weekly";
      Persistent = true;   # the box is off most of the time
      RandomizedDelaySec = "30min";
    };
  };

  # NixOS release the machine was first installed from. Leave as-is.
  system.stateVersion = "26.05";
}
