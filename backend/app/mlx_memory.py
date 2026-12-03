"""One GPU buffer-cache budget for search and picture descriptions."""

import sys

# Keep a small hot cache rather than MLX's default (nearly all RAM on a 16 GB Mac).
# This limits unused buffers, not model weights or working memory.
CACHE_LIMIT = 64 * 1024 * 1024


def configure():
    import mlx.core as mx

    mx.set_cache_limit(CACHE_LIMIT)
    return mx


def clear_cache() -> None:
    # CPU-only runs must not import MLX just to clean up.
    mx = sys.modules.get("mlx.core")
    if mx is not None:
        mx.clear_cache()


def trim_cache() -> None:
    # The limit is enforced on allocation; the last batch can leave extra buffers.
    mx = sys.modules.get("mlx.core")
    if mx is not None and mx.get_cache_memory() > CACHE_LIMIT:
        mx.clear_cache()
