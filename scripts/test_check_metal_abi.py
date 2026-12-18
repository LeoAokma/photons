#!/usr/bin/env python3
"""Self-tests for scripts/check-metal-abi.py using temporary fake Sources trees."""

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "check-metal-abi.py"


class CheckMetalABITests(unittest.TestCase):
    def run_check(self, metal_text, swift_text):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            kernels = root / "Sources" / "PhotonsCore" / "Kernels"
            swift_dir = root / "Sources" / "PhotonsCore"
            kernels.mkdir(parents=True)
            swift_dir.mkdir(parents=True, exist_ok=True)
            (kernels / "fake_kernel.metal").write_text(metal_text, encoding="utf-8")
            (swift_dir / "FakeGraph.swift").write_text(swift_text, encoding="utf-8")
            return subprocess.run(
                [sys.executable, str(SCRIPT), "--root", str(root)],
                capture_output=True,
                text=True,
            )

    def test_positive_matching_layout(self):
        metal = """
        #include <metal_stdlib>
        struct ColorParams {
            float a;      // scalar
            float2 b;     // 8-byte aligned -> offset 8
            float4 c;     // 16-byte aligned -> offset 16
        };
        kernel void k(constant ColorParams &p [[buffer(0)]]) {}
        """
        swift = """
        // Mirror with comments and default values allowed.
        private struct ColorParams {
            var a: Float = 0
            /// vector field
            var b: SIMD2<Float>
            let c: SIMD4<Float>
        }
        """
        result = self.run_check(metal, swift)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("metal ABI OK: 1 structs", result.stdout)

    def test_field_order_mismatch(self):
        metal = """
        struct ReorderParams {
            float a;
            float2 b;
            float4 c;
        };
        kernel void k(constant ReorderParams &p [[buffer(0)]]) {}
        """
        swift = """
        struct ReorderParams {
            var b: SIMD2<Float>
            var a: Float
            var c: SIMD4<Float>
        }
        """
        result = self.run_check(metal, swift)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("MISMATCH ReorderParams", result.stdout)

    def test_type_size_mismatch(self):
        metal = """
        struct BadTypeParams {
            float a;
            float2 b;
        };
        kernel void k(constant BadTypeParams &p [[buffer(0)]]) {}
        """
        swift = """
        struct BadTypeParams {
            var a: Float
            var b: SIMD4<Float>
        }
        """
        result = self.run_check(metal, swift)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("MISMATCH BadTypeParams", result.stdout)

    def test_missing_mirror_is_strict(self):
        metal = """
        struct MissingParams {
            float4 a;
        };
        kernel void k(constant MissingParams &p [[buffer(0)]]) {}
        """
        swift = """
        struct OtherParams {
            var a: SIMD4<Float>
        }
        """
        result = self.run_check(metal, swift)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("WARNING", result.stdout)
        self.assertIn("MissingParams", result.stdout)
        self.assertIn("OtherParams", result.stdout)

    def testVerifyTargetRunsAbiCheck(self):
        makefile = Path(__file__).resolve().parent.parent / "Makefile"
        if not makefile.exists():
            self.skipTest("Makefile not found")
        lines = makefile.read_text(encoding="utf-8").splitlines()
        verify_prereqs = None
        i = 0
        while i < len(lines):
            line = lines[i]
            if line.startswith("verify:"):
                collected = line[len("verify:"):]
                while collected.rstrip().endswith("\\") and i + 1 < len(lines):
                    i += 1
                    collected = collected.rstrip()[:-1] + " " + lines[i]
                verify_prereqs = collected.split("#", 1)[0]
                break
            i += 1
        self.assertIsNotNone(verify_prereqs, "Makefile has no verify: target")
        tokens = verify_prereqs.split()
        self.assertIn(
            "abi-check",
            tokens,
            "verify: prerequisites must include abi-check: " + verify_prereqs,
        )


if __name__ == "__main__":
    unittest.main()
