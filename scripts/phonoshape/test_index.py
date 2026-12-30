"""Synthetic build fixtures: no personal settings or production model required."""

from pathlib import Path
import tempfile
import unittest

from index import build


class IndexTest(unittest.TestCase):
    def test_terms_are_data_not_decoder_rules(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            xml = root / "package/nova/distribution.xml"
            manifest = root / "plugins/demo/manifest.yaml"
            xml.parent.mkdir(parents=True)
            manifest.parent.mkdir(parents=True)
            xml.write_text("<package><title>Product 重庆市</title></package>", encoding="utf8")
            manifest.write_text("name: '长江桥'\n", encoding="utf8")
            source = root / "words.tsv"
            source.write_text(
                "重\tvs\t500\n重\tis\t50\n庆\tqy\t50\n重庆\tisqy\t5\n市\tui\t10\n"
                "长\tvh\t45\n长\tih\t55\n江\tjd\t100\n桥\tqc\t20\n",
                encoding="utf8",
            )
            build(source, root)
            lex = root / "phonoshape.lex"
            idx = root / "phonoshape.idx"
            terms = root / "phonoshape.names"
            before = lex.read_bytes(), idx.read_bytes()
            self.assertEqual(terms.read_bytes(), b"")
            build(source, root, root)
            self.assertEqual((lex.read_bytes(), idx.read_bytes()), before)
            self.assertEqual(
                set(terms.read_text(encoding="utf8").splitlines()),
                {"isqyui\t重庆市", "ihjdqc\t长江桥"},
            )
            # Missing readings must not create a partial or stale entry.
            xml.write_text("<package><title>Product 未来城</title></package>", encoding="utf8")
            manifest.write_text("name: Unknown\n", encoding="utf8")
            build(source, root, root)
            self.assertEqual(terms.read_bytes(), b"")


if __name__ == "__main__":
    unittest.main()
