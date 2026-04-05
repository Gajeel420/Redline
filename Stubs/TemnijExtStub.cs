// Stub/shim for TemnijExt library (not publicly available on NuGet).
// Implements the minimal surface used by stealerchecker: FileCl, Shuffle, HashHelper.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading.Tasks;

namespace TemnijExt
{
    /// <summary>
    /// File utility class from TemnijExt. Wraps FileInfo and provides content + hashing helpers.
    /// </summary>
    public class FileCl
    {
        public FileInfo Info { get; }
        private readonly byte[] _bytes;

        private FileCl(string path)
        {
            Info = new FileInfo(path);
            _bytes = File.ReadAllBytes(path);
        }

        public static FileCl Load(string path) => new FileCl(path);

        public string GetContent() => Encoding.UTF8.GetString(_bytes);

        public HashHelper Hashes => new HashHelper(_bytes);
    }

    public class HashHelper
    {
        private readonly byte[] _data;

        public HashHelper(byte[] data) { _data = data; }

        /// <summary>CRC32 (ISO 3309 polynomial) of the file bytes, returned as 8-char hex.</summary>
        public string GetCRC32()
        {
            uint crc = 0xFFFFFFFF;
            foreach (byte b in _data)
            {
                crc ^= b;
                for (int j = 0; j < 8; j++)
                    crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
            }
            return (~crc).ToString("X8");
        }
    }

    /// <summary>Shuffle extension methods used by stealerchecker.</summary>
    public static class ShuffleExtensions
    {
        private static readonly Random _rng = new Random();

        public static IEnumerable<T> Shuffle<T>(this IEnumerable<T> source)
        {
            var list = source.ToList();
            for (int i = list.Count - 1; i > 0; i--)
            {
                int j = _rng.Next(i + 1);
                T tmp = list[i]; list[i] = list[j]; list[j] = tmp;
            }
            return list;
        }

        public static ParallelQuery<T> Shuffle<T>(this ParallelQuery<T> source)
            => source.AsEnumerable().Shuffle().AsParallel();
    }
}
