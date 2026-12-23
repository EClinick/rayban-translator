import io
import json
import sys
import tempfile
import time
import unittest
from contextlib import redirect_stdout
from pathlib import Path

import numpy as np

from translator import config
from translator.interfaces import SetupError, Transcript, Usage
from translator.pipeline import LocalPipeline, clauses
from translator.timing import LatencyLog

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "scripts"))
import latency_report  # noqa: E402


class OnePhrase:
    def accept(self, _chunk):
        return iter(())

    def finish(self):
        yield Transcript("hello", True, 0.0, 0.1)


class Translator:
    name = "fake"

    def __init__(self, error=None):
        self.error = error

    def translate(self, *_):
        time.sleep(0.03)
        yield "First clause here, "
        if self.error:
            raise self.error
        time.sleep(0.03)
        yield "then the second."

    def last_usage(self):
        return Usage("fake-model", 50, 0, 8, 0)


class Voice:
    name, sample_rate = "fake", 16000

    def __init__(self):
        self.said = []

    def stream(self, text):
        self.said.append(text)
        yield np.ones(160, dtype=np.float32)


class Out:
    def play(self, _samples, _rate, on_first_sample=None):
        if on_first_sample:
            on_first_sample(time.monotonic())


class Pipeline(unittest.TestCase):
    def run_once(self, **options):
        voice = Voice()
        with tempfile.TemporaryDirectory() as folder:
            log = LatencyLog(Path(folder) / "log.jsonl")
            LocalPipeline("en", "th", OnePhrase(), voice, **options).run(
                [np.zeros(1600, dtype=np.float32)], Out(), log)
            text = log.path.read_text()
        return voice, json.loads(text), text

    def test_translated(self):
        voice, record, raw = self.run_once(translator=Translator())
        stages = record["stages_ms"]
        self.assertGreater(stages["first_token"], 25)
        self.assertGreater(stages["full_translation"], stages["first_token"])
        self.assertIsNotNone(stages["end_to_end"])
        self.assertEqual(record["usage"]["input_tokens"], 50)
        self.assertEqual(" ".join(voice.said), "First clause here, then the second.")
        self.assertNotIn("hello", raw)

    def test_no_end_to_end_without_translation(self):
        _, record, _ = self.run_once(translator=None, stand_in=lambda _: "Prepared text.")
        self.assertTrue(record["translation_skipped"])
        self.assertIsNone(record["stages_ms"]["end_to_end"])
        self.assertIsNotNone(record["stages_ms"]["local_stages_only"])

    def test_failure_is_logged(self):
        _, record, _ = self.run_once(translator=Translator(RuntimeError("boom")))
        self.assertIn("boom", record["error"])

    def test_clauses(self):
        self.assertEqual(list(clauses(["Yes. It is ", "over there, on the", " left."], "en")),
                         ["Yes. It is over there,", "on the left."])

    def test_planned_backends_explain_themselves(self):
        settings = config.load()
        for name in config.PLANNED_BACKENDS:
            with self.assertRaisesRegex(SetupError, "not implemented"):
                config.create_backend(settings | {"backend": name}, "th", "en")


class Report(unittest.TestCase):
    def test_p90_is_nearest_rank(self):
        self.assertEqual(latency_report.p90(list(range(1, 11))), 9)
        self.assertEqual(latency_report.p90([5]), 5)

    def test_groups_and_failures(self):
        def record(value, kind="mic", error=None):
            return {"source": "th", "target": "en", "run": {"kind": kind}, "error": error,
                    "stages_ms": {"end_to_end": value}}
        out = io.StringIO()
        with redirect_stdout(out):
            latency_report.report([record(1000), record(2000), record(9, error="x"),
                                   record(50, "synthetic-wav")])
        self.assertIn("utterances: 2, failed: 1", out.getvalue())
        self.assertIn("1500", out.getvalue())
        self.assertEqual(out.getvalue().count("th -> en"), 2)


if __name__ == "__main__":
    unittest.main()
