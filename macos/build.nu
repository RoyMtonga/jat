#!/usr/bin/env nu

# Build the macOS Ghostty app using xcodebuild with a clean environment
# to avoid Nix shell interference (NIX_LDFLAGS, NIX_CFLAGS_COMPILE, etc.).

def main [
    --scheme: string = "Ghostty"       # Xcode scheme (Ghostty, DockTilePlugin)
    --configuration: string = "Debug"  # Build configuration (Debug, Release, ReleaseLocal)
    --action: string = "build"         # xcodebuild action (build, test, clean, etc.)
    --stage-update                     # Build alongside the running ReleaseLocal app.
] {
    let project = ($env.FILE_PWD | path join "Ghostty.xcodeproj")
    let build_dir = if $stage_update {
        if $configuration != "ReleaseLocal" or $action != "build" {
            error make {msg: "--stage-update requires --configuration ReleaseLocal and --action build"}
        }
        $env.FILE_PWD | path join "build" "Updates"
    } else {
        $env.FILE_PWD | path join "build"
    }

    # Skip UI tests for CLI-based invocations because it requires
    # special permissions.
    let skip_testing = if $action == "test" {
        [-skip-testing GhosttyUITests]
    } else {
        []
    }

    let staged_build_args = if $stage_update {
        let architecture = (^uname -m | str trim)
        [-destination $"platform=macOS,arch=($architecture)" $"ARCHS=($architecture)" "ONLY_ACTIVE_ARCH=YES"]
    } else {
        []
    }
    let developer_dir = if $stage_update {
        let xcode_default = "/Applications/Xcode.app/Contents/Developer"
        let developer = ($env.DEVELOPER_DIR? | default (if ($xcode_default | path exists) {
            $xcode_default
        } else {
            ^xcode-select -p | str trim
        }))
        [$"DEVELOPER_DIR=($developer)"]
    } else {
        []
    }

    (^env -i
        $"HOME=($env.HOME)"
        "PATH=/usr/bin:/bin:/usr/sbin:/sbin"
        ...$developer_dir
        xcodebuild
        -project $project
        -scheme $scheme
        -configuration $configuration
        $"SYMROOT=($build_dir)"
        ...$staged_build_args
        ...$skip_testing
        $action)
}
