from pathlib import Path
import os
import unittest
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[2]


@unittest.skipUnless(os.name == "posix", "Storage Box mounts use Linux CIFS and systemd")
class StorageBoxMountContractTests(unittest.TestCase):
    def test_mount_is_private_encrypted_and_returns_errors_on_disconnect(self):
        unit = (ROOT / "deploy/systemd/srv-vapor-storage.mount.in").read_text()
        self.assertIn("What=//@STORAGE_HOST@/@STORAGE_SHARE@", unit)
        self.assertIn("Where=/srv/vapor-storage", unit)
        self.assertIn("Type=cifs", unit)
        self.assertIn("credentials=@CREDENTIALS@", unit)
        self.assertIn("seal", unit)
        self.assertIn("soft", unit)
        self.assertNotIn("hard", unit)
        self.assertNotIn("password=", unit.lower())

    def test_mount_setup_requires_root_only_credentials_and_checks_real_cifs_mount(self):
        script = (ROOT / "deploy/scripts/configure-storage-box.sh").read_text()
        lib = (ROOT / "deploy/scripts/lib.sh").read_text()
        self.assertIn('VAPOR_CONFIG_DIR="${VAPOR_CONFIG_DIR:-/etc/vapor-server}"', lib)
        self.assertIn('${VAPOR_CONFIG_DIR}/storage-box.credentials', script)
        self.assertIn("0600", script)
        self.assertIn("findmnt", script)
        self.assertIn("cifs", script)
        self.assertIn("mountpoint", script)
        self.assertIn("Storage Box write/read/rename probe", script)
        self.assertIn("timeout 30s", script)

    def test_storage_credentials_reject_noncanonical_paths(self):
        lib = ROOT / "deploy/scripts/lib.sh"
        with tempfile.TemporaryDirectory() as temporary:
            result = subprocess.run(
                ["bash", "-c", 'source "$1"', "--", str(lib)],
                env={
                    **os.environ,
                    "VAPOR_CONFIG_DIR": temporary,
                    "VAPOR_STORAGE_CREDENTIALS": "/tmp/custom-storage-creds",
                },
                capture_output=True,
                text=True,
            )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("/etc/vapor-server/storage-box.credentials", result.stderr)

    def test_mount_setup_migrates_without_removing_local_sources(self):
        script = (ROOT / "deploy/scripts/configure-storage-box.sh").read_text()
        lib = (ROOT / "deploy/scripts/lib.sh").read_text()
        self.assertIn("VAPOR_STATE_ROOT=\"${VAPOR_STATE_ROOT:-/var/lib/vapor-server}\"", lib)
        self.assertIn('"${VAPOR_STATE_ROOT}/updates"', script)
        self.assertIn('"${VAPOR_STATE_ROOT}/build-cache"', script)
        self.assertIn("storage-tree-manifest.py", script)
        self.assertIn(".vapor-migrate-", script)
        self.assertIn("storage-box.state", script)
        self.assertNotIn("rm -rf -- \"${source}", script)

    def test_storage_services_require_mount_and_isolate_their_storage_roots(self):
        artifact = (ROOT / "deploy/systemd/vapor-artifact.service").read_text()
        cache = (ROOT / "deploy/systemd/vapor-build-cache.service").read_text()
        self.assertNotIn("Requires=srv-vapor\\x2dstorage.mount", artifact)
        self.assertIn("BindsTo=srv-vapor\\x2dstorage.mount", artifact)
        self.assertIn("After=network-online.target srv-vapor\\x2dstorage.mount", artifact)
        self.assertIn("ReadWritePaths=/srv/vapor-storage/artifact", artifact)
        self.assertNotIn("Requires=srv-vapor\\x2dstorage.mount", cache)
        self.assertIn("BindsTo=srv-vapor\\x2dstorage.mount", cache)
        self.assertIn("After=network-online.target srv-vapor\\x2dstorage.mount", cache)
        self.assertIn("ReadWritePaths=/srv/vapor-storage/build-cache", cache)

    def test_deploy_defaults_artifact_and_cache_to_distinct_storage_roots(self):
        lib = (ROOT / "deploy/scripts/lib.sh").read_text()
        bootstrap = (ROOT / "deploy/scripts/bootstrap-ubuntu.sh").read_text()
        self.assertIn("VAPOR_UPDATES_ROOT", lib)
        self.assertIn('VAPOR_STORAGE_MOUNT="${VAPOR_STORAGE_MOUNT:-/srv/vapor-storage}"', lib)
        self.assertIn('VAPOR_UPDATES_ROOT="${VAPOR_UPDATES_ROOT:-${VAPOR_STORAGE_MOUNT}/artifact}"', lib)
        self.assertIn("VAPOR_BUILD_CACHE_ROOT", lib)
        self.assertIn('VAPOR_BUILD_CACHE_ROOT="${VAPOR_BUILD_CACHE_ROOT:-${VAPOR_STORAGE_MOUNT}/build-cache}"', lib)
        self.assertIn("cifs-utils", bootstrap)

    def test_release_publisher_refuses_local_mountpoint_fallback(self):
        publisher = (ROOT / "deploy/scripts/publish-vapor-release-bundle.sh").read_text()
        self.assertIn('require_vapor_storage_root "${updates_root_input}" artifact', publisher)
        self.assertIn("findmnt", (ROOT / "deploy/scripts/lib.sh").read_text())

    def test_tree_manifest_is_stable_and_rejects_symlinks(self):
        script = ROOT / "deploy/scripts/storage-tree-manifest.py"
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary) / "tree"
            root.mkdir()
            (root / "nested").mkdir()
            (root / "nested/file").write_bytes(b"payload")
            first = subprocess.run(["python3", str(script), str(root)], capture_output=True, text=True)
            second = subprocess.run(["python3", str(script), str(root)], capture_output=True, text=True)
            self.assertEqual(first.returncode, 0, first.stderr)
            self.assertEqual(first.stdout, second.stdout)
            (root / "link").symlink_to(root / "nested/file")
            linked = subprocess.run(["python3", str(script), str(root)], capture_output=True, text=True)
            self.assertNotEqual(linked.returncode, 0)
            self.assertIn("link or special", linked.stderr)

    def test_tree_manifest_encodes_newlines_in_paths_without_ambiguity(self):
        script = ROOT / "deploy/scripts/storage-tree-manifest.py"
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary) / "tree"
            root.mkdir()
            (root / "one\ntwo").write_bytes(b"payload")
            result = subprocess.run(["python3", str(script), str(root)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('"one\\ntwo"', result.stdout)

    def test_migration_cleanup_and_restore_trap_share_one_exit_handler(self):
        script = (ROOT / "deploy/scripts/configure-storage-box.sh").read_text()
        self.assertIn('trap restore_migration_services_on_error EXIT', script)
        self.assertNotIn("trap 'rm -f", script)
        started = script.index("MIGRATION_SERVICE_STARTED=1", script.index("else\n  if [ \"${RESTORE_MODE}\" = 0 ]"))
        stopped = script.index('systemctl stop "${service}"', started)
        self.assertLess(started, stopped)

    def test_full_restore_only_preflights_before_quiescing_then_migrates_after_restore(self):
        restore = (ROOT / "deploy/scripts/restore-state.sh").read_text()
        preflight = restore.index('configure-storage-box.sh" --preflight')
        quiesce = restore.index('for service in "${STATEFUL_SERVICES[@]}"; do stop_if_loaded')
        activate = restore.index('configure-storage-box.sh" --restore')
        self.assertLess(preflight, quiesce)
        self.assertLess(quiesce, activate)

    def test_full_export_records_external_storage_without_duplicating_bulk_data(self):
        exporter = (ROOT / "deploy/scripts/export-state.sh").read_text()
        self.assertIn("--exclude='./updates'", exporter)
        self.assertIn("--exclude='./build-cache'", exporter)
        self.assertIn('require_vapor_storage_root "${VAPOR_UPDATES_ROOT}" artifact', exporter)
        self.assertIn('require_vapor_storage_root "${VAPOR_BUILD_CACHE_ROOT}" build-cache', exporter)
        self.assertNotIn('destination_tree="${BUNDLE_ROOT}/state/updates/${artifact_tree}"', exporter)
        self.assertIn('"external_storage_required": "true"', exporter)
        self.assertIn('"external_storage_data_included": "false"', exporter)
        self.assertIn('storage-box.credentials', exporter)

    def test_state_only_export_does_not_duplicate_remote_artifact_payload(self):
        exporter = (ROOT / "deploy/scripts/export-state-only.sh").read_text()
        validator = (ROOT / "deploy/scripts/state-bundle-validate.py").read_text()
        self.assertNotIn('require_vapor_storage_root "${VAPOR_UPDATES_ROOT}" artifact', exporter)
        self.assertNotIn('source="${VAPOR_UPDATES_ROOT}/${artifact_tree}"', exporter)
        self.assertNotIn('for artifact_tree in releases channels; do', exporter)
        self.assertIn("Hourly state bundles intentionally exclude that bulk payload.", exporter)
        # Older recovery bundles may still contain these paths.
        self.assertIn('f"{ROOT}/state/updates/channels/"', validator)

    def test_artifact_mutations_and_legacy_artifact_restore_share_publication_lock(self):
        publisher = (ROOT / "deploy/scripts/publish-vapor-release-bundle.sh").read_text()
        restore = (ROOT / "deploy/scripts/restore-state-only.sh").read_text()
        migration = (ROOT / "deploy/scripts/configure-storage-box.sh").read_text()
        for script in (publisher, restore):
            self.assertIn("/run/vapor-artifact-storage.lock", script)
            self.assertIn("flock -n 8", script)
        self.assertIn("/run/vapor-artifact-storage.lock", migration)
        self.assertIn("flock -n 7", migration)

    def test_restore_keeps_remote_artifact_root_and_preserves_credential_out_of_archives(self):
        restore = (ROOT / "deploy/scripts/restore-state-only.sh").read_text()
        full_restore = (ROOT / "deploy/scripts/restore-state.sh").read_text()
        self.assertIn('require_vapor_storage_root "${ARTIFACT_ROOT}" artifact', restore)
        self.assertIn('updates/releases) printf', restore)
        self.assertIn("storage-box.credentials", full_restore)
        self.assertIn("configure-storage-box.sh", full_restore)


if __name__ == "__main__":
    unittest.main()
