import Foundation

/// Manages only marked Kernfield compute resources. Project files are preserved.
enum KernfieldToolchainManager {
    /// Native image (arm64 on Apple silicon, amd64 on Intel). The tag changed
    /// from `kernfield-compute:13`, which was always built for amd64 and ran
    /// under Rosetta; an existing install rebuilds once and drops that image.
    static let image = "kernfield-compute:13-native"
    static let legacyImages = ["kernfield-compute:13"]
    /// MPI ranks exchange data through /dev/shm; Docker's default 64 MB is too small.
    static let sharedMemorySize = "2g"
    static let sharedMemoryBytes = "2147483648"
    static let container = "kernfield-compute"
    static let label = "org.kernfield.managed"

    static func installationScript(settings: ComputeSettings, host: HostHardware = .current()) -> String {
        let resources = settings.effectiveResources(for: host)
        switch settings.provider {
        case .multipass: return multipassInstall(settings, resources: resources)
        case .docker: return dockerInstall(settings, resources: resources)
        case .colima: return colimaInstall(resources: resources) + "\n" + dockerInstall(settings, resources: resources)
        }
    }

    static func uninstallScript(settings: ComputeSettings) -> String {
        switch settings.provider {
        case .multipass: return multipassUninstall(settings)
        case .docker: return dockerUninstall(context: ComputeProvider.docker.dockerContext)
        // Deleting Kernfield's own Colima profile removes its container and image too.
        case .colima: return colimaUninstall()
        }
    }

    /// Docker Desktop keeps its own VM size, so Kernfield limits only the
    /// container's CPU share there. Colima's VM is already sized by Kernfield.
    static func containerResourceArguments(settings: ComputeSettings, host: HostHardware = .current()) -> [String] {
        guard settings.provider == .docker else { return [] }
        return ["--cpus", String(settings.effectiveResources(for: host).cpus)]
    }

    private static func multipassInstall(_ settings: ComputeSettings, resources: ComputeResourcePlan) -> String {
        let vm = ShellQuoting.quote(settings.vmName)
        let host = ShellQuoting.quote(settings.macPath)
        let remote = ShellQuoting.quote(settings.remotePath)
        return """
        set -e
        export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
        if ! command -v multipass >/dev/null; then
          command -v brew >/dev/null || { echo 'Homebrew is required to install Multipass.'; exit 2; }
          brew install --cask multipass
        fi
        if multipass info \(vm) >/dev/null 2>&1; then
          multipass start \(vm) >/dev/null 2>&1 || true
          multipass exec \(vm) -- test -f /etc/kernfield-managed || { echo 'VM is not managed by Kernfield.'; exit 3; }
          echo 'Applying \(resources.cpus) CPUs and \(resources.memoryGiB) GB RAM to the Kernfield VM…'
          multipass stop \(vm)
          multipass set local.\(settings.vmName).cpus=\(resources.cpus)
          multipass set local.\(settings.vmName).memory=\(resources.memoryGiB)G
          multipass set local.\(settings.vmName).disk=\(resources.diskGiB)G 2>/dev/null || echo 'Disk size kept (Multipass can only grow disks).'
          multipass start \(vm)
        else
          multipass launch 22.04 --name \(vm) --cpus \(resources.cpus) --memory \(resources.memoryGiB)G --disk \(resources.diskGiB)G
          multipass exec \(vm) -- sudo touch /etc/kernfield-managed
        fi
        multipass exec \(vm) -- bash -lc 'set -e; sudo apt-get update; sudo apt-get install -y gmsh calculix-ccx curl ca-certificates software-properties-common; if ! test -f /opt/openfoam13/etc/bashrc; then curl -fsSL https://dl.openfoam.org/gpg.key | sudo tee /etc/apt/trusted.gpg.d/openfoam.asc >/dev/null; sudo add-apt-repository -y "http://dl.openfoam.org/ubuntu main dev"; sudo apt-get update; sudo apt-get install -y openfoam13; fi'
        mkdir -p \(host)
        multipass umount \(vm):\(remote) >/dev/null 2>&1 || true
        multipass mount \(host) \(vm):\(remote)
        """
    }

    private static func multipassUninstall(_ settings: ComputeSettings) -> String {
        let vm = ShellQuoting.quote(settings.vmName)
        return """
        set -e
        command -v multipass >/dev/null || { echo 'Multipass is unavailable.'; exit 2; }
        if ! multipass info \(vm) >/dev/null 2>&1; then echo 'No Kernfield VM found.'; exit 0; fi
        multipass start \(vm) >/dev/null 2>&1 || true
        multipass exec \(vm) -- test -f /etc/kernfield-managed || { echo 'VM is not managed by Kernfield.'; exit 3; }
        multipass stop \(vm)
        multipass delete --purge \(vm)
        echo 'Kernfield VM deleted. Project data was preserved.'
        """
    }

    /// Installs Colima and the Docker CLI through Homebrew and starts the
    /// Kernfield-owned Colima profile with the planned resources. On Apple
    /// silicon the VM uses Apple's Virtualization framework (virtiofs mounts);
    /// OpenFOAM runs natively from the arm64 packages, no Rosetta needed.
    private static func colimaInstall(resources: ComputeResourcePlan) -> String {
        let profile = ComputeProvider.colimaProfile
        return """
        set -e
        export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
        command -v brew >/dev/null || { echo 'Homebrew is required to install Colima: https://brew.sh'; exit 2; }
        command -v colima >/dev/null || brew install colima
        command -v docker >/dev/null || brew install docker
        vm_flags=""
        if test "$(uname -m)" = arm64; then
          vm_flags="--vm-type vz"
        fi
        if colima list 2>/dev/null | grep -q '^\(profile) '; then
          # Existing profile: CPU and memory can change on restart; the disk keeps its size.
          echo 'Restarting Colima profile \(profile) with \(resources.cpus) CPUs and \(resources.memoryGiB) GB RAM…'
          colima stop --profile \(profile) >/dev/null 2>&1 || true
          colima start --profile \(profile) --cpu \(resources.cpus) --memory \(resources.memoryGiB)
        else
          echo 'Creating Colima profile \(profile) with \(resources.cpus) CPUs, \(resources.memoryGiB) GB RAM and \(resources.diskGiB) GB disk…'
          colima start --profile \(profile) --cpu \(resources.cpus) --memory \(resources.memoryGiB) --disk \(resources.diskGiB) $=vm_flags
        fi
        """
    }

    private static func colimaUninstall() -> String {
        let profile = ComputeProvider.colimaProfile
        return """
        export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
        if command -v colima >/dev/null && colima list 2>/dev/null | grep -q '^\(profile) '; then
          colima delete --profile \(profile) --force
          echo 'Kernfield Colima profile deleted. Other Colima profiles were not touched.'
        fi
        """
    }

    private static func dockerInstall(_ settings: ComputeSettings, resources: ComputeResourcePlan) -> String {
        let host = ShellQuoting.quote(settings.macPath)
        let remotePath = settings.remotePath.isEmpty ? "/workspace" : settings.remotePath
        let remote = ShellQuoting.quote(remotePath)
        let expectedMount = ShellQuoting.quote(settings.macPath + ":" + remotePath)
        let context = settings.provider.dockerContext
        let limits = containerResourceArguments(settings: settings).joined(separator: " ")
        return """
        set -e
        export PATH="$HOME/.docker/bin:/Applications/Docker.app/Contents/Resources/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
        export DOCKER_CONTEXT=\(context)
        command -v docker >/dev/null || { echo 'The Docker CLI is missing.'; exit 2; }
        docker info >/dev/null
        if docker container inspect \(container) >/dev/null 2>&1; then
          test "$(docker container inspect -f '{{index .Config.Labels "\(label)"}}' \(container))" = true || { echo 'Container name is in use by another application.'; exit 3; }
          docker start \(container) >/dev/null || true
          if test "$(docker container inspect -f '{{.Config.Image}}' \(container))" = \(ShellQuoting.quote(image)) &&
             test "$(docker container inspect -f '{{.HostConfig.ShmSize}}' \(container))" = \(sharedMemoryBytes) &&
             test "$(docker container inspect -f '{{range .Mounts}}{{.Source}}:{{.Destination}}{{end}}' \(container))" = \(expectedMount) &&
             docker exec \(container) bash -lc 'test -f /opt/openfoam13/etc/bashrc && command -v gmsh && command -v ccx && . /opt/openfoam13/etc/bashrc && command -v blockMesh' >/dev/null 2>&1; then
            echo 'Kernfield Docker environment is ready.'
            exit 0
          fi
          docker rm -f \(container) >/dev/null
        fi
        if docker image inspect \(image) >/dev/null 2>&1; then
          test "$(docker image inspect -f '{{index .Config.Labels "\(label)"}}' \(image))" = true || { echo 'Image name is in use by another application.'; exit 3; }
        fi
        mkdir -p \(host)
        build_dir=$(mktemp -d)
        trap 'rm -rf "$build_dir"' EXIT
        cat > "$build_dir/Dockerfile" <<'DOCKERFILE'
        FROM ubuntu:22.04
        LABEL org.kernfield.managed="true"
        ENV DEBIAN_FRONTEND=noninteractive
        ENV OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1
        RUN apt-get update && apt-get install -y gmsh calculix-ccx curl ca-certificates software-properties-common && \\
            curl -fsSL https://dl.openfoam.org/gpg.key > /etc/apt/trusted.gpg.d/openfoam.asc && \\
            add-apt-repository -y "http://dl.openfoam.org/ubuntu main dev" && \\
            apt-get update && apt-get install -y openfoam13 && rm -rf /var/lib/apt/lists/*
        CMD ["sleep", "infinity"]
        DOCKERFILE
        docker build -t \(image) "$build_dir"
        docker run -d --shm-size \(sharedMemorySize) --name \(container) --label \(label)=true \(limits) --mount type=bind,source=\(host),target=\(remote) \(image) >/dev/null
        for legacy in \(legacyImages.map(ShellQuoting.quote).joined(separator: " ")); do
          if test "$(docker image inspect -f '{{index .Config.Labels "\(label)"}}' "$legacy" 2>/dev/null)" = true; then
            docker image rm "$legacy" >/dev/null 2>&1 && echo "Removed the previous amd64 image $legacy."
          fi
        done
        echo 'Kernfield Docker environment is ready.'
        """
    }

    private static func dockerUninstall(context: String) -> String {
        """
        set -e
        export PATH="$HOME/.docker/bin:/Applications/Docker.app/Contents/Resources/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
        export DOCKER_CONTEXT=\(context)
        command -v docker >/dev/null || { echo 'Docker is unavailable.'; exit 2; }
        docker info >/dev/null || { echo 'Start the Docker engine before removing Kernfield resources.'; exit 2; }
        if docker container inspect \(container) >/dev/null 2>&1; then
          test "$(docker container inspect -f '{{index .Config.Labels "\(label)"}}' \(container))" = true || { echo 'Container is not managed by Kernfield.'; exit 3; }
          docker rm -f \(container)
        fi
        if docker image inspect \(image) >/dev/null 2>&1; then
          test "$(docker image inspect -f '{{index .Config.Labels "\(label)"}}' \(image))" = true || { echo 'Image is not managed by Kernfield.'; exit 3; }
          docker image rm \(image)
        fi
        echo 'Kernfield Docker resources removed. Project data was preserved.'
        """
    }

    /// Runs a setup script; `onOutput` receives the growing log about twice a second.
    static func run(script: String, onOutput: (@Sendable (String) -> Void)? = nil) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let logURL = FileManager.default.temporaryDirectory.appendingPathComponent("kernfield-setup-\(UUID().uuidString).log")
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
            defer { try? FileManager.default.removeItem(at: logURL) }
            let handle = try FileHandle(forWritingTo: logURL)
            defer { try? handle.close() }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-lc", script]
            process.standardOutput = handle
            process.standardError = handle
            try process.run()
            KernfieldManagedProcessRegistry.shared.register(process)
            var lastSize: UInt64 = 0
            while process.isRunning {
                try await Task.sleep(for: .milliseconds(500))
                guard let onOutput,
                      let size = (try? FileManager.default.attributesOfItem(atPath: logURL.path)[.size] as? NSNumber)?.uint64Value,
                      size != lastSize else { continue }
                lastSize = size
                onOutput(OpenFOAMMeshPipeline.readLogTail(at: logURL, maxBytes: 24_000))
            }
            process.waitUntilExit()
            KernfieldManagedProcessRegistry.shared.unregister(process)
            let output = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
            guard process.terminationStatus == 0 else { throw ComputeBackendError.executionFailed(output) }
            return output
        }.value
    }
}
