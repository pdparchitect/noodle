// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

// Compile with NoodleAgent.cs and /main:Noodle.PasteTests. No system clipboard is accessed.
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace Noodle {
    static class PasteTests {
        static void Require(bool ok) { if (!ok) throw new Exception("Unexpected paste result"); }

        static void Reject(byte[] bytes, Func<IntPtr> focus, Action<string> write) {
            try { Paste.Apply(bytes, focus, write, () => {}); }
            catch (IOException error) {
                Require(error.Message == "Windows could not paste. Focus the destination and try again.");
                return;
            }
            catch (InvalidDataException error) { Require(error.Message.StartsWith("Paste needs text")); return; }
            throw new Exception("Accepted invalid paste");
        }

        static void Main(string[] args) {
            int maximumBytes = int.Parse(args[0]);
            IntPtr target = new IntPtr(1);
            int writes = 0, keys = 0;
            Action<string> write = value => writes++;
            var text = new string('a', 4097) + "\r\n\u00e9\n\U0001F34C";
            var bytes = Encoding.UTF8.GetBytes(text);
            Paste.Apply(bytes, () => target, value => { Require(value == text); write(value); }, () => keys++);
            Require(writes == 1 && keys == 1);
            var limit = Encoding.UTF8.GetBytes(new string('\u00e9', maximumBytes / 2));
            Paste.Apply(limit, () => target, write, () => keys++);
            Require(writes == 2 && keys == 2);
            Reject(new byte[0], () => target, write);
            Reject(new byte[] { 65, 0, 66 }, () => target, write);
            Reject(new byte[] { 65, 0xc0, 0xaf }, () => target, write);
            Reject(Encoding.UTF8.GetBytes(new string('a', maximumBytes + 1)), () => target, write);
            Reject(bytes, () => IntPtr.Zero, write);
            Reject(bytes, () => target, value => { throw new Exception(value); });
            Require(writes == 2);
            PasteChangedFocus(bytes);
            Require(Marshal.SizeOf(typeof(Paste).GetNestedType("Input", System.Reflection.BindingFlags.NonPublic)) ==
                    (IntPtr.Size == 8 ? 40 : 28));
            Console.WriteLine("Windows guest paste checks passed.");
        }

        static void PasteChangedFocus(byte[] bytes) {
            int keys = 0;
            var target = new IntPtr(1);
            try { Paste.Apply(bytes, () => target, value => target = new IntPtr(2), () => keys++); }
            catch (IOException) { Require(keys == 0); return; }
            throw new Exception("Pasted into changed focus");
        }
    }
}
