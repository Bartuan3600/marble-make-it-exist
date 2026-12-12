"""Record a routine: the engine names exactly the macOS permission that is off (no prompts, no desktop)."""
import unittest

from backend.watch.teach_mac import RECORD_PERMISSIONS, missing_permissions, permission_message


class _Mac:
    def __init__(self, ax, screen):
        self.ax, self.screen = ax, screen

    def accessibility_ok(self):
        return self.ax

    def screen_recording_ok(self):
        return self.screen


class _Quartz:
    def __init__(self, listen):
        self.listen = listen

    def CGPreflightListenEventAccess(self):  # noqa: N802 (Quartz name)
        return self.listen


class TeachPermissions(unittest.TestCase):
    def test_names_only_the_missing_permissions_in_order(self):
        self.assertEqual(missing_permissions(_Mac(True, True), _Quartz(True)), [])
        self.assertEqual(missing_permissions(_Mac(True, False), _Quartz(False)), ["Screen Recording", "Input Monitoring"])
        self.assertEqual(missing_permissions(_Mac(False, True), _Quartz(True)), ["Accessibility"])
        self.assertEqual(RECORD_PERMISSIONS, ("Accessibility", "Screen Recording", "Input Monitoring"))

    def test_message_matches_the_app_wording(self):
        # Same text as RecordAccess.message in desktop-native/Sources/PipCore/RecordAccess.swift.
        self.assertEqual(permission_message(["Screen Recording", "Input Monitoring"]),
                         "Turn on Etc. in Privacy & Security › Screen Recording, Input Monitoring, "
                         "then quit and reopen Etc. and record again.")


if __name__ == "__main__":
    unittest.main()
