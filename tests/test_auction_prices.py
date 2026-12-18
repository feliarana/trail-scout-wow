"""inventory.load_auctionator reads the price database in both shapes Auctionator saves."""
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent.parent / "tools"))

import cbor2  # noqa: E402

import config  # noqa: E402
import inventory  # noqa: E402


def lua_string(blob):
    return '"' + "".join(f"\\{b}" for b in blob) + '"'


class LoadAuctionator(unittest.TestCase):
    def load(self, realm_value):
        text = f'AUCTIONATOR_PRICE_DATABASE = {{ ["__dbversion"] = 8, ["PvP Horde"] = {realm_value} }}\n'
        with tempfile.TemporaryDirectory() as folder:
            saved = pathlib.Path(folder) / "Auctionator.lua"
            saved.write_bytes(text.encode("latin-1"))
            before, config.AUCTIONATOR_SV = config.AUCTIONATOR_SV, saved
            try:
                return inventory.load_auctionator()[0]
            finally:
                config.AUCTIONATOR_SV = before

    def test_one_blob_per_realm(self):
        blob = cbor2.dumps({b"2592": {b"m": 219, b"a": {b"2524": 7}}})
        self.assertEqual(self.load(lua_string(blob))[2592]["min"], 219)

    def test_a_realm_split_into_chunks(self):
        first = cbor2.dumps({b"2592": {b"m": 219, b"a": {b"2524": 7}}})
        second = cbor2.dumps({b"4306": {b"m": 197, b"a": {b"2524": 3}}})
        prices = self.load(f'{{ ["1"] = {lua_string(first)}, ["2"] = {lua_string(second)} }}')
        self.assertEqual((prices[2592]["min"], prices[4306]["min"]), (219, 197))

    def test_an_empty_chunk_is_skipped(self):
        # Seen in game: chunk "0" holding a CBOR null beside the real ones, plus a "serialized" flag.
        first = cbor2.dumps({b"2592": {b"m": 219, b"a": {b"2524": 7}}})
        prices = self.load(f'{{ ["0"] = {lua_string(cbor2.dumps(None))}, ["1"] = {lua_string(first)}, '
                           f'["serialized"] = true }}')
        self.assertEqual(prices[2592]["min"], 219)


if __name__ == "__main__":
    unittest.main()
