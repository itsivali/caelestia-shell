pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Caelestia.Config
import Caelestia.I18n
import qs.components
import qs.services
import qs.modules.nexus.common

// NixOS updates through the ivali control plane. The page only reads
// `ivali updates --json` and asks for a deploy with `ivali updates apply`,
// which starts the GitOps reconciler; building and activation happen in the
// reconciler and the root gitops-activate service, never in the shell.
PageBase {
    id: root

    title: Tr.tr("Updates")

    readonly property string terminalCmd: (GlobalConfig.general.apps.terminal ?? []).join(" ")

    // Last `ivali updates --json` result (schema 1), or null
    property var status: null
    property bool checking
    property bool requesting
    property string error
    property string lastChecked

    readonly property bool deploying: status?.reconciler === "active" || status?.reconciler === "activating"
    readonly property bool canDeploy: !!status && status.updateAvailable && !deploying && !requesting

    function shortSha(sha: string): string {
        return sha ? sha.slice(0, 8) : "";
    }

    function refresh(withRemote: bool): void {
        root.checking = withRemote;
        statusProc.withRemote = withRemote;
        statusProc.running = false;
        statusProc.running = true;
    }

    function deploy(): void {
        root.requesting = true;
        root.error = "";
        applyProc.running = false;
        applyProc.running = true;
    }

    function showLog(): void {
        Quickshell.execDetached([...GlobalConfig.general.apps.terminal, `${Quickshell.shellDir}/assets/wrap_term_launch.sh`, "journalctl", "-fu", "gitops-reconciler"]);
    }

    Component.onCompleted: refresh(true)

    ColumnLayout {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        width: root.cappedWidth
        spacing: Tokens.spacing.extraSmall / 2

        // PageBase only accepts a single Item child, so helpers live in the layout
        Process {
            id: statusProc

            property bool withRemote

            command: withRemote ? ["ivali", "updates", "--check", "--json"] : ["ivali", "updates", "--json"]

            stdout: StdioCollector {
                onStreamFinished: {
                    try {
                        const s = JSON.parse(text);
                        if (s.schema !== 1)
                            throw new Error(`unsupported schema ${s.schema}`);
                        root.status = s;
                        root.error = "";
                    } catch (e) {
                        root.error = Tr.tr("Unexpected reply from ivali: %1").arg(e.message);
                    }
                }
            }

            onExited: exitCode => {
                if (statusProc.withRemote) {
                    root.checking = false;
                    root.lastChecked = Qt.formatTime(new Date(), Units.twelveHourClock ? "hh:mm a" : "hh:mm");
                }
                if (exitCode !== 0)
                    root.error = Tr.tr("ivali updates failed (exit %1)").arg(exitCode);
            }
        }

        Process {
            id: applyProc

            command: ["ivali", "updates", "apply", "--json"]

            stderr: StdioCollector {
                id: applyErr
            }

            onExited: exitCode => {
                root.requesting = false;
                if (exitCode !== 0)
                    root.error = Tr.tr("Deploy request refused: %1").arg(applyErr.text.trim() || exitCode);
                root.refresh(false);
            }
        }

        // While a deploy runs, follow the reconciler without hitting the remote
        Timer {
            interval: 5000
            repeat: true
            running: root.deploying && root.visible
            onTriggered: root.refresh(false)
        }

        SectionHeader {
            first: true
            text: Tr.tr("System")
        }

        InfoRow {
            first: true
            icon: "deployed_code"
            label: Tr.tr("Running generation")
            value: root.status ? `${root.status.running.generation || "?"}` : "…"
        }

        InfoRow {
            icon: root.status?.rebootPending ? "restart_alt" : "check_circle"
            label: Tr.tr("Boot generation")
            value: root.status ? `${root.status.boot.generation || "?"}` : "…"
            subtext: root.status?.rebootPending ? Tr.tr("Reboot to switch to it; the running generation stays in the boot menu") : ""
        }

        InfoRow {
            last: true
            icon: root.status?.deploy.state === "failed" ? "error" : "history"
            iconColour: root.status?.deploy.state === "failed" ? Colours.palette.m3error : Colours.palette.m3onSurfaceVariant
            label: Tr.tr("Last deploy")
            value: root.status ? `${root.status.deploy.state} ${root.shortSha(root.status.deploy.commit)}`.trim() : "…"
            subtext: root.status?.deploy.error || root.status?.deploy.timestamp || ""
        }

        SectionHeader {
            text: Tr.tr("Configuration")
        }

        InfoRow {
            first: true
            icon: root.error ? "cloud_off" : root.status?.updateAvailable ? "update" : "check_circle"
            iconColour: root.error ? Colours.palette.m3error : Colours.palette.m3onSurfaceVariant
            label: root.error ? Tr.tr("Couldn't check for updates") : root.checking ? Tr.tr("Checking…") : !root.status?.remoteCommit ? Tr.tr("GitOps branch not checked") : root.status.updateAvailable ? Tr.tr("Update available") : Tr.tr("Up to date")
            value: root.shortSha(root.status?.remoteCommit ?? "")
            subtext: root.error
        }

        InfoRow {
            last: true
            icon: root.deploying ? "sync" : "schedule"
            label: Tr.tr("GitOps reconciler")
            value: root.status?.reconciler ?? "…"
        }

        SectionHeader {
            text: Tr.tr("Actions")
        }

        RowButton {
            first: true
            icon: "refresh"
            text: Tr.tr("Check for updates")
            subtext: Tr.tr("Compares the deployed commit with the GitOps branch")
            trailingIcon: root.checking ? "sync" : ""
            disabled: root.checking
            onClicked: root.refresh(true)
        }

        RowButton {
            icon: "system_update_alt"
            text: root.deploying ? Tr.tr("Deploying…") : Tr.tr("Deploy update")
            subtext: Tr.tr("Builds and activates the GitOps branch (desktop changes wait for a reboot)")
            trailingIcon: root.requesting || root.deploying ? "sync" : ""
            disabled: !root.canDeploy
            onClicked: root.deploy()
        }

        RowButton {
            icon: "terminal"
            text: Tr.tr("Show deploy log")
            subtext: root.terminalCmd ? Tr.tr("journalctl -fu gitops-reconciler in %1").arg(root.terminalCmd) : Tr.tr("journalctl -fu gitops-reconciler")
            trailingIcon: "open_in_new"
            onClicked: root.showLog()
        }

        RowButton {
            last: true
            icon: "history"
            text: Tr.tr("Last checked")
            subtext: root.lastChecked ? Tr.tr("at %1").arg(root.lastChecked) : Tr.tr("Not checked yet in this session")
        }
    }
}
