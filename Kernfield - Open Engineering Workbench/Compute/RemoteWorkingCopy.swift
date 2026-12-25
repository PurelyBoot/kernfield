//
//  RemoteWorkingCopy.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Shell fragments that run a heavy OpenFOAM step in a copy of the case on
/// the VM's (or container's) own disk instead of the folder shared with the Mac.
///
/// OpenFOAM writes many small files per rank and write interval. Over the
/// shared mount (sshfs for Multipass, virtiofs for Colima) every one of those
/// writes crosses the VM boundary. With a working copy the case is read once,
/// the solver works locally, and only files that changed travel back.
///
/// Logs, PID and rank files are written straight to the case on the shared mount
/// (`$kf_src`), so progress parsing and cancel work exactly as before.
///
/// Usage inside a remote script:
///
///     <enter>            defines kf_src / kf_scratch / kf_leave and cds into the work folder
///     … OpenFOAM tools … logs go to "$kf_src"/'log.x'
///     kf_leave           copies changed files back, removes the copy, cds to $kf_src
enum RemoteWorkingCopy {
    /// Environment variable that overrides the setting inside the VM (1/0).
    static let toggleVariable = "KERNFIELD_WORKING_COPY"
    /// Root folder for working copies on the VM disk.
    static let rootExpression = "${KERNFIELD_WORKING_COPY_ROOT:-$HOME/.kernfield-working-copies}"
    /// Marker written after the copy-in; files newer than it are copied back.
    static let markerName = ".kernfield.working-copy-marker"

    /// Copies the case into a working folder when enabled and there is room,
    /// otherwise stays in the shared folder. Always defines `kf_leave`.
    /// GNU tar exit status 1 ("file changed as we read it", e.g. the app
    /// writing its timing file meanwhile) is accepted; only 2 is fatal.
    ///
    /// Excluded from the copy: old `processor*` decompositions, `VTK` exports
    /// and logs — none of them are inputs to meshing or solving. Stale
    /// decompositions in the shared folder are removed, because the step
    /// replaces them anyway.
    static func enter(remoteCase: String, enabled: Bool) -> String {
        """
        kf_src=\(ShellQuoting.quote(remoteCase)); kf_scratch=''; \
        cd "$kf_src" || exit 1; \
        kf_leave() { \
          [ -n "$kf_scratch" ] || return 0; \
          if ( set -o pipefail; cd "$kf_scratch" && { find . -path './processor*' -prune -o \\( -type f -o -type l \\) -newer "$kf_scratch/\(markerName)" ! -name '\(markerName)' -print0 | tar --warning=no-file-changed --null -T - -cf -; [ $? -le 1 ]; } | tar -C "$kf_src" -xf - ); then \
            cd "$kf_src"; rm -rf "$kf_scratch"; kf_scratch=''; \
          else \
            cd "$kf_src"; echo "Kernfield: copying results back failed; they remain in $kf_scratch"; return 1; \
          fi; \
        }; \
        if [ "${\(toggleVariable):-\(enabled ? 1 : 0)}" = 1 ]; then \
          kf_root="\(rootExpression)"; \
          mkdir -p "$kf_root" && find "$kf_root" -mindepth 1 -maxdepth 1 -mmin +1440 -exec rm -rf {} + 2>/dev/null; \
          kf_need=$(du -sk constant 2>/dev/null | awk '{print $1}'); \
          kf_free=$(df -Pk "$kf_root" 2>/dev/null | awk 'NR==2{print $4}'); \
          if [ -n "$kf_need" ] && [ -n "$kf_free" ] && [ "$kf_free" -gt $(( kf_need * 4 + 2097152 )) ]; then \
            kf_scratch="$kf_root/$(printf '%s' "$kf_src" | md5sum | cut -c1-12)"; \
            rm -rf "$kf_scratch"; \
            if mkdir -p "$kf_scratch" && ( set -o pipefail; { tar -C "$kf_src" --warning=no-file-changed --exclude='./processor*' --exclude='./VTK' --exclude='./heat' --exclude='./log.*' --exclude='./.kernfield.*' -cf - .; [ $? -le 1 ]; } | tar -C "$kf_scratch" -xf - ) && touch "$kf_scratch/\(markerName)" && cd "$kf_scratch"; then \
              echo "Kernfield: working copy on the VM disk: $kf_scratch"; \
              rm -rf "$kf_src"/processor[0-9]*; \
            else \
              cd "$kf_src"; rm -rf "$kf_scratch"; kf_scratch=''; \
              echo 'Kernfield: could not create a working copy on the VM disk; working in the case folder directly.'; \
            fi; \
          else \
            echo 'Kernfield: not enough free VM disk for a working copy; working in the case folder directly.'; \
          fi; \
        fi;
        """
    }

    /// Path of a file in the shared case folder (logs, PID and rank files).
    static func shared(_ fileName: String) -> String {
        "\"$kf_src\"/\(ShellQuoting.quote(fileName))"
    }
}
