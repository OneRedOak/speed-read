import importlib.util
import pathlib
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "sr_tts_server", ROOT / "daemon" / "sr_tts_server.py"
)
server = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(server)


class FakeConnection:
    def __init__(self, chunks):
        self.chunks = list(chunks)
        self.timeout = None

    def settimeout(self, timeout):
        self.timeout = timeout

    def recv(self, _size):
        return self.chunks.pop(0) if self.chunks else b""


class RequestReaderTests(unittest.TestCase):
    def test_rejects_oversized_line_even_when_newline_arrives_with_it(self):
        conn = FakeConnection([b"x" * (server.MAX_REQUEST_BYTES + 1) + b"\n"])
        with self.assertRaises(server.RequestTooLarge):
            server._read_request_line(conn)

    def test_returns_only_first_request_line(self):
        conn = FakeConnection([b'{"token":"a"}\nignored'])
        self.assertEqual(server._read_request_line(conn), b'{"token":"a"}')


@unittest.skipUnless(
    importlib.util.find_spec("numpy"), "numpy not installed"
)
class TrimEdgeSilenceTests(unittest.TestCase):
    SAMPLE_RATE = 24000

    def _segment(self, lead_s, speech_s, trail_s):
        import numpy as np

        lead = np.zeros(int(lead_s * self.SAMPLE_RATE), dtype=np.float32)
        speech = np.full(int(speech_s * self.SAMPLE_RATE), 0.5, dtype=np.float32)
        trail = np.zeros(int(trail_s * self.SAMPLE_RATE), dtype=np.float32)
        return np.concatenate([lead, speech, trail])

    def test_trims_edges_keeping_pad(self):
        audio = self._segment(0.4, 1.0, 0.6)
        trimmed = server._trim_edge_silence(audio, self.SAMPLE_RATE)
        expected = (1.0 + 2 * server.TRIM_PAD_SECONDS) * self.SAMPLE_RATE
        self.assertAlmostEqual(trimmed.size, expected, delta=2)

    def test_short_edges_left_alone(self):
        audio = self._segment(0.02, 1.0, 0.02)
        trimmed = server._trim_edge_silence(audio, self.SAMPLE_RATE)
        self.assertEqual(trimmed.size, audio.size)

    def test_all_silent_segment_untouched(self):
        import numpy as np

        audio = np.zeros(6000, dtype=np.float32)
        trimmed = server._trim_edge_silence(audio, self.SAMPLE_RATE)
        self.assertEqual(trimmed.size, 6000)

    def test_empty_segment_untouched(self):
        import numpy as np

        audio = np.zeros(0, dtype=np.float32)
        self.assertEqual(server._trim_edge_silence(audio, self.SAMPLE_RATE).size, 0)

    def test_quiet_speech_trims_relative_to_peak(self):
        audio = self._segment(0.4, 1.0, 0.6) * 0.01
        trimmed = server._trim_edge_silence(audio, self.SAMPLE_RATE)
        expected = (1.0 + 2 * server.TRIM_PAD_SECONDS) * self.SAMPLE_RATE
        self.assertAlmostEqual(trimmed.size, expected, delta=2)


class IdleWatchdogTests(unittest.TestCase):
    def test_active_client_blocks_idle_exit(self):
        original_time = server.last_request_time
        original_active = server.active_clients
        try:
            server.last_request_time = 0
            server.active_clients = 1
            should_exit, _, active = server._idle_state(server.IDLE_TIMEOUT + 1)
            self.assertFalse(should_exit)
            self.assertEqual(active, 1)

            server.active_clients = 0
            should_exit, _, _ = server._idle_state(server.IDLE_TIMEOUT + 1)
            self.assertTrue(should_exit)
        finally:
            server.last_request_time = original_time
            server.active_clients = original_active


class KeepLoadedTests(unittest.TestCase):
    """sr asks for a long idle timeout so the model stays loaded between reads."""

    def test_a_long_timeout_keeps_an_idle_engine_alive(self):
        from unittest.mock import patch

        original_time = server.last_request_time
        original_active = server.active_clients
        try:
            server.last_request_time = 1_000_000
            server.active_clients = 0
            one_year = 365 * 24 * 3600
            with patch.object(server, "IDLE_TIMEOUT", one_year):
                # Idle for a week: still loaded.
                should_exit, remaining, _ = server._idle_state(1_000_000 + 7 * 24 * 3600)
                self.assertFalse(should_exit)
                self.assertGreater(remaining, 0)
            with patch.object(server, "IDLE_TIMEOUT", 3600):
                should_exit, _, _ = server._idle_state(1_000_000 + 3599)
                self.assertFalse(should_exit)
                should_exit, _, _ = server._idle_state(1_000_000 + 3601)
                self.assertTrue(should_exit)
        finally:
            server.last_request_time = original_time
            server.active_clients = original_active


class OutputVersionTests(unittest.TestCase):
    def test_successful_response_identifies_live_output_semantics(self):
        import json
        import tempfile
        from unittest.mock import patch, Mock

        conn = Mock()
        request = json.dumps({"token": "test", "text": "test", "voice": "bf_lily"}).encode()
        with tempfile.NamedTemporaryFile() as audio:
            audio.write(b"audio")
            audio.flush()
            with patch.object(server, "AUTH_TOKEN", "test"), \
                    patch.object(server, "_read_request_line", return_value=request), \
                    patch.object(server, "_client_gone", return_value=False), \
                    patch.object(server, "generate_audio", return_value=audio.name), \
                    patch.object(server, "_release_model_scratch"), patch.object(server, "log"):
                server.handle_client(conn)
        response = json.loads(conn.sendall.call_args.args[0])
        self.assertEqual(response["status"], "ok")
        self.assertEqual(response["output_version"], "kokoro-82M-t3")


class GenerationFailureTests(unittest.TestCase):
    def test_exhausted_workarounds_fail_instead_of_returning_silence(self):
        import sys
        from unittest.mock import patch, Mock

        model = Mock()
        model.generate.side_effect = ValueError("[broadcast_shapes] secret text")
        # This path must raise before any array operations, so it can be
        # verified without downloading numpy or the actual voice model.
        with patch.object(server, "model", model), patch.object(server, "log"), \
                patch.dict(sys.modules, {"numpy": Mock()}):
            with self.assertRaisesRegex(RuntimeError, "^local synthesis workaround exhausted$"):
                server._generate_segments("fragment", "bf_lily", 1, "b", None)
        self.assertEqual(model.generate.call_count, 4)

    def test_unrelated_model_errors_are_not_retried(self):
        import sys
        from unittest.mock import patch, Mock

        model = Mock()
        model.generate.side_effect = ValueError("unrelated")
        with patch.object(server, "model", model), \
                patch.dict(sys.modules, {"numpy": Mock()}):
            with self.assertRaises(ValueError):
                server._generate_segments("fragment", "bf_lily", 1, "b", None)
        self.assertEqual(model.generate.call_count, 1)


class NoAudioTests(unittest.TestCase):
    """Text with nothing to pronounce is a skippable fragment, not a failure."""

    def _handle(self, generate_side_effect):
        import json
        from unittest.mock import patch, Mock

        conn = Mock()
        request = json.dumps({"token": "test", "text": "|", "voice": "bm_george"}).encode()
        with patch.object(server, "AUTH_TOKEN", "test"), \
                patch.object(server, "_read_request_line", return_value=request), \
                patch.object(server, "_client_gone", return_value=False), \
                patch.object(server, "generate_audio", side_effect=generate_side_effect), \
                patch.object(server, "_release_model_scratch"), patch.object(server, "log"):
            server.handle_client(conn)
        return json.loads(conn.sendall.call_args.args[0])

    def test_no_audio_is_reported_with_its_own_code(self):
        response = self._handle(server.NoAudioError())
        self.assertEqual(response, {"status": "error", "message": "no_audio"})

    def test_client_knows_every_request_level_rejection(self):
        """The Swift client stops a read on request-level rejections and
        skips a fragment on anything else; the two lists must not drift."""
        import re

        root = pathlib.Path(__file__).resolve().parents[2]
        daemon = (root / "daemon" / "sr_tts_server.py").read_text()
        client = (root / "Sources" / "SRCore" / "Kokoro" / "KokoroProvider.swift").read_text()
        literals = set(re.findall(r'"status": "error", "message": "([^"]+)"', daemon))
        literals.discard("...")  # protocol docstring placeholder
        self.assertEqual(
            literals,
            {"request too large", "unauthorized", "invalid request fields", "invalid speed"})
        block = client[client.index("static let protocolRejections"):]
        block = block[:block.index("]")]
        for message in literals:
            self.assertIn(f'"{message}"', block)

    def test_other_failures_still_report_only_the_exception_class(self):
        response = self._handle(RuntimeError("secret text"))
        self.assertEqual(response, {"status": "error", "message": "RuntimeError"})

    @unittest.skipUnless(importlib.util.find_spec("numpy"), "numpy not installed")
    def test_model_yielding_nothing_raises_no_audio(self):
        import sys
        import tempfile
        # Import before patching sys.modules: a first import inside
        # patch.dict is rolled back on exit, and numpy's C extension cannot
        # be loaded twice in one process.
        import numpy  # noqa: F401
        from unittest.mock import patch, Mock

        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(server, "TMP_ROOT", tmp), \
                patch.object(server, "_generate_segments", return_value=[]), \
                patch.dict(sys.modules, {"mlx_audio": Mock(), "mlx_audio.audio_io": Mock()}):
            with self.assertRaises(server.NoAudioError):
                server.generate_audio("|", "bm_george", 1.0, "b")
            # The temp dir for the failed generation is cleaned up.
            self.assertEqual(list(pathlib.Path(tmp).iterdir()), [])

    @unittest.skipUnless(importlib.util.find_spec("numpy"), "numpy not installed")
    def test_zero_length_segments_count_as_no_audio(self):
        import sys
        import tempfile
        import numpy as np
        from unittest.mock import patch, Mock

        empty = [(np.zeros(0, dtype=np.float32), 24000)]
        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(server, "TMP_ROOT", tmp), \
                patch.object(server, "_generate_segments", return_value=empty), \
                patch.dict(sys.modules, {"mlx_audio": Mock(), "mlx_audio.audio_io": Mock()}):
            with self.assertRaises(server.NoAudioError):
                server.generate_audio("|", "bm_george", 1.0, "b")


class WarmupAndScratchPolicyTests(unittest.TestCase):
    def test_select_warmup_voice_uses_configured_or_falls_back_safely(self):
        from unittest.mock import patch

        with patch.object(server, "WARMUP_VOICE", "af_bella"):
            self.assertEqual(server._select_warmup_voice(), ("af_bella", "a"))
        with patch.object(server, "WARMUP_VOICE", "bf_lily"):
            self.assertEqual(server._select_warmup_voice(), ("bf_lily", "b"))
        with patch.object(server, "WARMUP_VOICE", "../bad-voice"):
            self.assertEqual(server._select_warmup_voice(), ("af_heart", "a"))

    def test_release_model_scratch_flushes_periodically_or_on_force(self):
        import sys
        from unittest.mock import patch, Mock

        fake_mx = Mock()
        fake_mx.get_cache_memory.return_value = 1024
        fake_mx.clear_cache = Mock()
        fake_mlx = Mock()
        fake_mlx.core = fake_mx
        original_count = server.generations_since_flush
        try:
            server.generations_since_flush = 0
            with patch.dict(sys.modules, {"mlx": fake_mlx, "mlx.core": fake_mx}):
                # Normal request below flush interval and cache cap: no Metal flush.
                server._release_model_scratch(force=False)
                self.assertEqual(fake_mx.clear_cache.call_count, 0)

                # Forced cleanup (cancel/error) flushes immediately.
                server._release_model_scratch(force=True)
                self.assertEqual(fake_mx.clear_cache.call_count, 1)

                # High cache memory triggers immediate flush even when force=False.
                fake_mx.get_cache_memory.return_value = server.MLX_CACHE_CAP_BYTES + 1
                server._release_model_scratch(force=False)
                self.assertEqual(fake_mx.clear_cache.call_count, 2)
        finally:
            server.generations_since_flush = original_count


if __name__ == "__main__":
    unittest.main()
