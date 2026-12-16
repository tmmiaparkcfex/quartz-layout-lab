import unittest

from verify_ipa import APP, LOAD, MAIN, REEXPORT, WEAK, Image, closure


class ClosureTests(unittest.TestCase):
    def setUp(self):
        self.smb = APP + "/Frameworks/AMSMB2.framework/AMSMB2"
        self.child = APP + "/Frameworks/Child.framework/Child"
        self.images = {
            MAIN: Image(17 << 16, rpaths=["@executable_path/Frameworks"],
                        loads=[(LOAD, "@rpath/AMSMB2.framework/AMSMB2")], text_size=100),
            self.smb: Image(13 << 16, "@rpath/AMSMB2.framework/AMSMB2",
                            rpaths=["/usr/lib/swift"],
                            loads=[(REEXPORT, "@rpath/Child.framework/Child")], text_size=50),
            self.child: Image(13 << 16, "@rpath/Child.framework/Child",
                              loads=[(WEAK, "@rpath/Optional.dylib")], text_size=30),
        }

    def test_inherited_rpath_and_optional_dependency(self):
        self.assertEqual(closure(self.images), set(self.images))

    def test_first_archive_missing_smb(self):
        del self.images[self.smb]
        with self.assertRaisesRegex(ValueError, "missing @rpath/AMSMB2"):
            closure(self.images)

    def test_missing_transitive_reexport(self):
        del self.images[self.child]
        with self.assertRaisesRegex(ValueError, "missing @rpath/Child"):
            closure(self.images)

    def test_wrong_rpath_case(self):
        self.images[MAIN].rpaths = ["@loader_path/frameworks"]
        with self.assertRaisesRegex(ValueError, "missing @rpath/AMSMB2"):
            closure(self.images)

    def test_cannot_load_a_stub(self):
        self.images[self.smb].text_size = 0
        with self.assertRaisesRegex(ValueError, "empty executable"):
            closure(self.images)
