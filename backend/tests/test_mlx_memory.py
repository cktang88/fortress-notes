"""A small warm GPU cache, including cleanup without importing MLX on the CPU."""

import sys
import types
import unittest
from unittest.mock import Mock, patch

from app import captions, embeddings, mlx_memory


class MlxMemoryTests(unittest.TestCase):
    def test_configure_caps_the_shared_allocator(self) -> None:
        core = Mock()
        package = types.ModuleType("mlx")
        package.core = core
        with patch.dict(sys.modules, {"mlx": package, "mlx.core": core}):
            self.assertIs(mlx_memory.configure(), core)
        core.set_cache_limit.assert_called_once_with(64 * 1024 * 1024)

    def test_idle_cleanup_preserves_small_caches_and_releases_excess(self) -> None:
        core = Mock()
        with patch.dict(sys.modules, {"mlx.core": core}):
            for size in (0, mlx_memory.CACHE_LIMIT, mlx_memory.CACHE_LIMIT + 1):
                core.get_cache_memory.return_value = size
                mlx_memory.trim_cache()
            core.clear_cache.assert_called_once_with()

    def test_cpu_cleanup_does_not_import_mlx(self) -> None:
        with patch.dict(sys.modules):
            sys.modules.pop("mlx.core", None)
            with patch("builtins.__import__", side_effect=AssertionError("unexpected import")):
                mlx_memory.trim_cache()
                mlx_memory.clear_cache()

    def test_caption_unload_releases_weights_before_clearing_buffers(self) -> None:
        def cleared() -> None:
            self.assertIsNone(captions._model)

        with patch.object(captions, "_model", object()), patch.object(
            mlx_memory, "clear_cache", side_effect=cleared
        ) as clear:
            captions.unload()
        clear.assert_called_once_with()

    def test_indexing_only_trims_when_work_is_finished(self) -> None:
        settings = types.SimpleNamespace(precompute_query_embeddings=True, reindex_interval_s=5)
        with patch.object(embeddings, "get_settings", return_value=settings), patch.object(
            embeddings, "load_model", return_value=object()
        ), patch.object(embeddings, "warm_index", side_effect=[True, False, False]), patch.object(
            embeddings, "_warm_queries", side_effect=[True, False]
        ), patch.object(embeddings._encoder, "run") as run:
            indexer = embeddings.Reindexer()
            self.assertEqual(indexer.step(), 0)
            self.assertEqual(indexer.step(), 0)
            run.assert_not_called()
            self.assertEqual(indexer.step(), 5)
        run.assert_called_once_with(mlx_memory.trim_cache, embeddings._BACKGROUND)

    def test_caption_idle_trims_after_the_queue_is_drained(self) -> None:
        describer = captions.Describer()
        describer.db_path = "unused"
        with patch.object(captions, "downloaded", return_value=True), patch.object(
            captions, "_model", object()
        ), patch.object(captions, "process_one", side_effect=[True, False]), patch.object(
            mlx_memory, "trim_cache"
        ) as trim:
            self.assertEqual(describer.step(), 0)
            trim.assert_not_called()
            self.assertIsNone(describer.step())
        trim.assert_called_once_with()
