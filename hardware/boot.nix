{ lib, pkgs, modulesPath, ... }: {
    imports = [
        (modulesPath + "/installer/scan/not-detected.nix")
    ];

    boot = {
        kernelPackages = pkgs.linuxPackages_xanmod_latest;

        initrd = {
            kernelModules = [
                "nvidia"
                "nvidia_drm"
                "nvidia_modeset"
                "nvidia_uvm"
            ];

            availableKernelModules = [
                "ahci"
                "nvme"
                "sd_mod"
                "usb_storage"
                "usbhid"
                "xhci_pci"
            ];
        };

        kernelModules = [
            "k10temp"
        ];

        kernelParams = [
            "amd_pstate=active"
            "nvidia-drm.fbdev=1"
            "nvidia-drm.modeset=1"
            "pcie_aspm=off"
        ];

        extraModprobeConfig = "options nvidia " + lib.concatStringsSep " " [
            "NVreg_PreserveVideoMemoryAllocations=1"
            "NVreg_UsePageAttributeTable=1"
        ];

        blacklistedKernelModules = [
            "nouveau"
            "i2c-nvidia_gpu"
        ];

        kernel.sysctl = {
            "fs.inotify.max_user_watches" = 2097152;
            "vm.max_map_count" = 2147483642;
            "kernel.unprivileged_bpf_disabled" = 1;
            "net.core.bpf_jit_harden" = 2;
            "kernel.kptr_restrict" = 2;
            "kernel.yama.ptrace_scope" = 1;

            # Not a router: never emit ICMP redirects; drop RFC 1337 TIME-WAIT
            # assassination; no on-demand line-discipline module autoload.
            "net.ipv4.conf.all.send_redirects" = 0;
            "net.ipv4.conf.default.send_redirects" = 0;
            "net.ipv4.tcp_rfc1337" = 1;
            "dev.tty.ldisc_autoload" = 0;

            # zram swap (./filesystems.nix): no readahead of swap pages
            # (each is decompressed individually anyway).
            "vm.page-cluster" = 0;
            # Prefer compressing idle anonymous pages over dropping
            # page cache: swap is RAM-speed here, so the kernel docs suggest
            # values above 100.
            "vm.swappiness" = 150;

            # Fragmentation headroom (2026-12-14): an order-3 (32 KiB)
            # kmalloc in nvidia_drm's atomic-state alloc, called from KWin,
            # found no free block above 8 KiB, and the OOM killer fired
            # with 22 GiB swap and ~7 GiB page cache still available.
            # A bigger free reserve, earlier kswapd wake-up and more
            # proactive compaction keep higher-order blocks available.
            "vm.min_free_kbytes" = 262144;       # 256 MiB (was 66 MiB)
            "vm.watermark_scale_factor" = 125;   # default 10
            "vm.compaction_proactiveness" = 40;  # default 20
        };

        loader = {
            grub.enable = false;
            timeout = 3;

            systemd-boot = {
                enable = true;
                editor = false;
                configurationLimit = 3;
                memtest86.enable = true;
                consoleMode = "auto";
            };

            efi = {
                canTouchEfiVariables = true;
                efiSysMountPoint = "/boot/efi";
            };
        };

        swraid.enable = false;
        tmp.cleanOnBoot = true;
    };

    environment.etc."kernel/install.conf".text = "layout=bls\n";
}

# <> #
