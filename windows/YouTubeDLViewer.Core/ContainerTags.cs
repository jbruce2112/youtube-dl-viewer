using System.Text;

namespace YouTubeDLViewer;

/// <summary>
/// Channel, date, description, source URL, and duration stored in the media container.
/// Only the file header is examined. Cluster and mdat payloads are skipped, not read.
/// </summary>
internal static class ContainerTags
{
    /// <summary>Bump this when header parsing changes so the next rescan rereads files already indexed.</summary>
    internal const int MetadataVersion = 2;

    internal sealed record Value
    {
        public string? Title { get; init; }

        public string? Artist { get; init; }

        public string? Channel { get; init; }

        public string? UploadDate { get; init; }

        public string? VideoDescription { get; init; }

        public string? WebpageUrl { get; init; }

        public double? Duration { get; init; }
    }

    internal static Value Read(string path)
    {
        try
        {
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            var fileSize = stream.Length;
            var magic = new byte[4];
            var read = stream.Read(magic, 0, magic.Length);
            if (read < 4)
            {
                return new Value();
            }

            var cursor = new Cursor(stream, fileSize);
            if (magic[0] == 0x1A && magic[1] == 0x45 && magic[2] == 0xDF && magic[3] == 0xA3)
            {
                return Map(ReadMatroska(cursor));
            }

            return Map(ReadMp4(cursor));
        }
        catch (IOException)
        {
            return new Value();
        }
        catch (UnauthorizedAccessException)
        {
            return new Value();
        }
    }

    private const long MaxOffset = 8 * 1024 * 1024;
    private const int MaxStringBytes = 256 * 1024;
    private const ulong ClusterId = 0x1F43B675;
    private const ulong SegmentId = 0x18538067;
    private const ulong TagsId = 0x1254C367;
    private const ulong TagId = 0x7373;
    private const ulong SimpleTagId = 0x67C8;
    private const ulong TagNameId = 0x45A3;
    private const ulong TagStringId = 0x4487;
    private const ulong InfoId = 0x1549A966;
    private const ulong TitleId = 0x7BA9;
    private const ulong TimecodeScaleId = 0x2AD7B1;
    private const ulong DurationId = 0x4489;
    private const ulong EbmlId = 0x1A45DFA3;

    private static Value Map(Collected collected)
    {
        var fields = collected.Fields;
        var artist = First(fields, ["ARTIST", "AUTHOR", "PERFORMER"]);
        var channel = First(fields, ["CHANNEL", "PUBLISHER"]) ?? artist;
        var description = First(fields, ["DESCRIPTION", "SYNOPSIS"]);
        fields.TryGetValue("COMMENT", out var comment);
        string? url = null;
        if (fields.TryGetValue("PURL", out var purl) && purl.Contains("://", StringComparison.Ordinal))
        {
            url = purl;
        }
        else if (comment != null && comment.Contains("://", StringComparison.Ordinal))
        {
            url = comment;
        }

        var about = description;
        if (about == null && comment != null && !comment.Contains("://", StringComparison.Ordinal))
        {
            about = comment;
        }

        double? duration = collected.DurationSeconds;
        if (duration == null && collected.DurationTicks is double ticks)
        {
            duration = ticks * collected.TimecodeScale / 1_000_000_000d;
        }

        return new Value
        {
            Title = fields.TryGetValue("TITLE", out var title) ? title : null,
            Artist = artist,
            Channel = channel,
            UploadDate = NormalizeDate(fields.TryGetValue("DATE", out var date) ? date : null),
            VideoDescription = about,
            WebpageUrl = url,
            Duration = UsableDuration(duration),
        };
    }

    /// <summary>Reject empty, corrupt, or absurd lengths. A week covers any archive video here.</summary>
    private static double? UsableDuration(double? seconds)
    {
        if (seconds is not double value || !double.IsFinite(value) || value <= 0 || value >= 7 * 24 * 60 * 60)
        {
            return null;
        }

        return value;
    }

    private static string? First(Dictionary<string, string> fields, string[] keys)
    {
        foreach (var key in keys)
        {
            if (fields.TryGetValue(key, out var value) && value.Length > 0)
            {
                return value;
            }
        }

        return null;
    }

    private static string? NormalizeDate(string? raw)
    {
        if (raw == null)
        {
            return null;
        }

        var digits = new string(raw.Where(char.IsDigit).ToArray());
        if (digits.Length < 8)
        {
            return null;
        }

        return digits[..8];
    }

    private static Collected ReadMatroska(Cursor cursor)
    {
        var collected = new Collected();
        var stopped = false;
        ParseMatroska(cursor, cursor.FileSize, collected, ref stopped, 0);
        return collected;
    }

    private static void ParseMatroska(Cursor cursor, long end, Collected collected, ref bool stopped, int depth)
    {
        if (depth >= 12)
        {
            return;
        }

        while (!stopped && cursor.Offset < end && cursor.Offset < MaxOffset)
        {
            var start = cursor.Offset;
            var id = cursor.ReadId();
            var size = cursor.ReadSize();
            if (id == null || size == null)
            {
                return;
            }

            if (id.Value == ClusterId)
            {
                stopped = true;
                return;
            }

            long contentEnd;
            if (size.Value.Unknown)
            {
                contentEnd = Math.Min(end, MaxOffset);
            }
            else if (cursor.Offset > cursor.FileSize || size.Value.Value > cursor.FileSize - cursor.Offset)
            {
                return;
            }
            else
            {
                contentEnd = cursor.Offset + size.Value.Value;
            }

            var container = id.Value is EbmlId or SegmentId or TagsId or TagId or InfoId;
            if (id.Value == SimpleTagId)
            {
                ReadSimpleTag(cursor, contentEnd, collected.Fields);
                cursor.Offset = contentEnd;
            }
            else if (container)
            {
                ParseMatroska(cursor, contentEnd, collected, ref stopped, depth + 1);
                if (!stopped)
                {
                    cursor.Offset = contentEnd;
                }
            }
            else if (id.Value == TitleId && !collected.Fields.ContainsKey("TITLE"))
            {
                var text = cursor.ReadString(size.Value.Unknown ? 0 : size.Value.Value);
                if (text != null)
                {
                    collected.Fields["TITLE"] = text;
                }

                cursor.Offset = contentEnd;
            }
            else if (id.Value == TimecodeScaleId && !size.Value.Unknown && size.Value.Value is >= 1 and <= 8)
            {
                var scale = cursor.ReadUInt(size.Value.Value);
                if (scale is > 0)
                {
                    collected.TimecodeScale = scale.Value;
                }

                cursor.Offset = contentEnd;
            }
            else if (id.Value == DurationId && !size.Value.Unknown && size.Value.Value is 4 or 8)
            {
                if (collected.DurationTicks == null)
                {
                    var ticks = cursor.ReadFloat(size.Value.Value);
                    if (ticks != null)
                    {
                        collected.DurationTicks = ticks;
                    }
                }

                cursor.Offset = contentEnd;
            }
            else if (size.Value.Unknown)
            {
                return;
            }
            else
            {
                cursor.Offset = contentEnd;
            }

            if (cursor.Offset <= start)
            {
                return;
            }
        }
    }

    private static void ReadSimpleTag(Cursor cursor, long end, Dictionary<string, string> fields)
    {
        string? name = null;
        while (cursor.Offset < end && cursor.Offset < MaxOffset)
        {
            var start = cursor.Offset;
            var id = cursor.ReadId();
            var size = cursor.ReadSize();
            if (id == null || size == null)
            {
                return;
            }

            long contentEnd;
            if (size.Value.Unknown)
            {
                contentEnd = end;
            }
            else if (cursor.Offset > cursor.FileSize || size.Value.Value > cursor.FileSize - cursor.Offset)
            {
                return;
            }
            else
            {
                contentEnd = cursor.Offset + size.Value.Value;
            }

            if (id.Value == TagNameId)
            {
                var raw = cursor.ReadString(size.Value.Unknown ? 0 : size.Value.Value);
                name = raw?.ToUpperInvariant().Replace("\0", "", StringComparison.Ordinal);
                cursor.Offset = contentEnd;
            }
            else if (id.Value == TagStringId)
            {
                if (name != null && !fields.ContainsKey(name))
                {
                    var text = cursor.ReadString(size.Value.Unknown ? 0 : size.Value.Value);
                    if (text != null)
                    {
                        fields[name] = text;
                    }
                }

                cursor.Offset = contentEnd;
            }
            else if (id.Value == SimpleTagId)
            {
                ReadSimpleTag(cursor, contentEnd, fields);
                cursor.Offset = contentEnd;
            }
            else if (size.Value.Unknown)
            {
                return;
            }
            else
            {
                cursor.Offset = contentEnd;
            }

            if (cursor.Offset <= start)
            {
                return;
            }
        }
    }

    private static Collected ReadMp4(Cursor cursor)
    {
        var collected = new Collected();
        WalkAtoms(cursor, cursor.FileSize, collected, false, 0);
        return collected;
    }

    private static void WalkAtoms(Cursor cursor, long end, Collected collected, bool insideList, int depth)
    {
        if (depth >= 8)
        {
            return;
        }

        while (cursor.Offset + 8 <= end)
        {
            var start = cursor.Offset;
            var header = cursor.ReadBytes(8);
            if (header == null)
            {
                return;
            }

            var rawSize = ((long)header[0] << 24) | ((long)header[1] << 16) | ((long)header[2] << 8) | header[3];
            var type = header.AsSpan(4, 4);
            long headerLength = 8;
            long total;
            if (rawSize == 1)
            {
                var extended = cursor.ReadBytes(8);
                if (extended == null || extended.Length != 8)
                {
                    return;
                }

                headerLength = 16;
                total = 0;
                foreach (var part in extended)
                {
                    total = (total << 8) | part;
                }
            }
            else if (rawSize == 0)
            {
                total = cursor.FileSize - start;
            }
            else
            {
                total = rawSize;
            }

            if (total < headerLength || start > cursor.FileSize || total > cursor.FileSize - start)
            {
                return;
            }

            var atomEnd = start + total;
            var kind = Latin1.GetString(type);
            if (kind is "mdat" or "free" or "wide" or "skip" or "trak" or "mdia")
            {
                cursor.Offset = atomEnd;
            }
            else if (kind == "mvhd")
            {
                if (collected.DurationSeconds == null)
                {
                    collected.DurationSeconds = ReadMovieHeader(cursor, atomEnd);
                }

                cursor.Offset = atomEnd;
            }
            else if (kind is "moov" or "udta" or "ilst")
            {
                WalkAtoms(cursor, atomEnd, collected, kind == "ilst" || insideList, depth + 1);
                cursor.Offset = atomEnd;
            }
            else if (kind == "meta")
            {
                cursor.Offset = Math.Min(atomEnd, cursor.Offset + 4);
                WalkAtoms(cursor, atomEnd, collected, insideList, depth + 1);
                cursor.Offset = atomEnd;
            }
            else if (insideList)
            {
                var field = FieldName(type);
                if (!collected.Fields.ContainsKey(field))
                {
                    var text = ReadDataAtom(cursor, atomEnd);
                    if (text != null)
                    {
                        collected.Fields[field] = text;
                    }
                }

                cursor.Offset = atomEnd;
            }
            else
            {
                cursor.Offset = atomEnd;
            }

            if (cursor.Offset <= start)
            {
                return;
            }
        }
    }

    private static string FieldName(ReadOnlySpan<byte> type)
    {
        if (type.SequenceEqual(CopyrightArt) || type.SequenceEqual("aART"u8))
        {
            return "ARTIST";
        }

        if (type.SequenceEqual(CopyrightNam))
        {
            return "TITLE";
        }

        if (type.SequenceEqual(CopyrightDes) || type.SequenceEqual("desc"u8) || type.SequenceEqual("ldes"u8))
        {
            return "DESCRIPTION";
        }

        if (type.SequenceEqual(CopyrightCmt))
        {
            return "COMMENT";
        }

        if (type.SequenceEqual(CopyrightDay))
        {
            return "DATE";
        }

        if (type.SequenceEqual("purl"u8))
        {
            return "PURL";
        }

        return "OTHER";
    }

    private static readonly byte[] CopyrightArt = [0xA9, 0x41, 0x52, 0x54];
    private static readonly byte[] CopyrightNam = [0xA9, 0x6E, 0x61, 0x6D];
    private static readonly byte[] CopyrightDes = [0xA9, 0x64, 0x65, 0x73];
    private static readonly byte[] CopyrightCmt = [0xA9, 0x63, 0x6D, 0x74];
    private static readonly byte[] CopyrightDay = [0xA9, 0x64, 0x61, 0x79];

    /// <summary>An iTunes <c>data</c> child: 8 byte header, 4 byte type, 4 byte locale, then the text.</summary>
    private static string? ReadDataAtom(Cursor cursor, long end)
    {
        while (cursor.Offset + 8 <= end)
        {
            var header = cursor.ReadBytes(8);
            if (header == null)
            {
                return null;
            }

            var size = ((long)header[0] << 24) | ((long)header[1] << 16) | ((long)header[2] << 8) | header[3];
            var type = Latin1.GetString(header, 4, 4);
            if (size < 8 || cursor.Offset < 8 || size > end - (cursor.Offset - 8))
            {
                return null;
            }

            var payload = size - 8;
            if (type == "data" && payload > 8)
            {
                _ = cursor.ReadBytes(8);
                return cursor.ReadString(payload - 8);
            }

            cursor.Offset += payload;
        }

        return null;
    }

    /// <summary>Movie header duration is an integer tick count divided by the timescale.</summary>
    private static double? ReadMovieHeader(Cursor cursor, long end)
    {
        var head = cursor.ReadBytes(4);
        if (head == null || head.Length == 0)
        {
            return null;
        }

        var version = head[0];
        var timeBytes = version == 1 ? 16 : 8;
        var durationBytes = version == 1 ? 8 : 4;
        if (cursor.Offset + timeBytes + 4 + durationBytes > end)
        {
            return null;
        }

        cursor.Offset += timeBytes;
        var scale = cursor.ReadUInt(4);
        var ticks = cursor.ReadUInt(durationBytes);
        if (scale is not > 0 || ticks == null)
        {
            return null;
        }

        return UsableDuration((double)ticks.Value / scale.Value);
    }

    private readonly struct ElementSize(long value, bool unknown)
    {
        public long Value { get; } = value;

        public bool Unknown { get; } = unknown;
    }

    private sealed class Collected
    {
        public Dictionary<string, string> Fields { get; } = new(StringComparer.Ordinal);

        /// <summary>Nanoseconds per Matroska timecode. The spec default is 1_000_000.</summary>
        public double TimecodeScale { get; set; } = 1_000_000;

        /// <summary>Matroska Duration element, in TimecodeScale units. Not yet converted to seconds.</summary>
        public double? DurationTicks { get; set; }

        /// <summary>MP4 movie-header duration, already in seconds.</summary>
        public double? DurationSeconds { get; set; }
    }

    private sealed class Cursor(FileStream stream, long fileSize)
    {
        private long _offset;
        private long _windowStart;
        private byte[] _window = [];

        public long FileSize { get; } = fileSize;

        public long Offset
        {
            get => _offset;
            set => _offset = value;
        }

        public ulong? ReadId()
        {
            var first = Peek(0);
            if (first == null)
            {
                return null;
            }

            var length = VintLength(first.Value);
            if (length <= 0 || length > 4)
            {
                return null;
            }

            var bytes = ReadBytes(length);
            if (bytes == null)
            {
                return null;
            }

            ulong raw = 0;
            foreach (var part in bytes)
            {
                raw = (raw << 8) | part;
            }

            return raw;
        }

        public ElementSize? ReadSize()
        {
            var first = Peek(0);
            if (first == null)
            {
                return null;
            }

            var length = VintLength(first.Value);
            if (length <= 0 || length > 8)
            {
                return null;
            }

            var bytes = ReadBytes(length);
            if (bytes == null)
            {
                return null;
            }

            ulong raw = 0;
            foreach (var part in bytes)
            {
                raw = (raw << 8) | part;
            }

            var marker = 1UL << (7 * length);
            var value = raw & (marker - 1);
            if (value > long.MaxValue)
            {
                return null;
            }

            return new ElementSize((long)value, value == marker - 1);
        }

        public string? ReadString(long byteCount)
        {
            if (byteCount <= 0)
            {
                return null;
            }

            var count = (int)Math.Min(byteCount, MaxStringBytes);
            var data = ReadBytes(count);
            if (data == null)
            {
                return null;
            }

            if (byteCount > count)
            {
                _offset += byteCount - count;
            }

            string text;
            try
            {
                text = Utf8.GetString(data);
            }
            catch (DecoderFallbackException)
            {
                text = Latin1.GetString(data);
            }

            var trimmed = text.Trim();
            if (trimmed.Length == 0)
            {
                return null;
            }

            if (trimmed.Length > Metadata.MaxDescriptionCharacters)
            {
                return trimmed[..Metadata.MaxDescriptionCharacters];
            }

            return trimmed;
        }

        public ulong? ReadUInt(long byteCount)
        {
            if (byteCount < 1 || byteCount > 8)
            {
                return null;
            }

            var data = ReadBytes((int)byteCount);
            if (data == null)
            {
                return null;
            }

            ulong raw = 0;
            foreach (var part in data)
            {
                raw = (raw << 8) | part;
            }

            return raw;
        }

        public double? ReadFloat(long byteCount)
        {
            if (byteCount == 4)
            {
                var data = ReadBytes(4);
                if (data == null)
                {
                    return null;
                }

                if (BitConverter.IsLittleEndian)
                {
                    Array.Reverse(data);
                }

                return BitConverter.ToSingle(data, 0);
            }

            if (byteCount == 8)
            {
                var data = ReadBytes(8);
                if (data == null)
                {
                    return null;
                }

                if (BitConverter.IsLittleEndian)
                {
                    Array.Reverse(data);
                }

                return BitConverter.ToDouble(data, 0);
            }

            return null;
        }

        public byte[]? ReadBytes(int count)
        {
            if (count <= 0 || !Fill(count))
            {
                return null;
            }

            var start = (int)(_offset - _windowStart);
            var slice = new byte[count];
            Array.Copy(_window, start, slice, 0, count);
            _offset += count;
            return slice;
        }

        private byte? Peek(int delta)
        {
            if (!Fill(delta + 1))
            {
                return null;
            }

            return _window[(int)(_offset - _windowStart) + delta];
        }

        private bool Fill(int count)
        {
            var needed = _offset + count;
            if (needed <= _windowStart + _window.Length && _offset >= _windowStart)
            {
                return true;
            }

            if (_offset >= FileSize)
            {
                return false;
            }

            stream.Seek(_offset, SeekOrigin.Begin);
            var amount = (int)Math.Min(256 * 1024, FileSize - _offset);
            if (amount < count)
            {
                return false;
            }

            var data = new byte[amount];
            var read = 0;
            while (read < amount)
            {
                var n = stream.Read(data, read, amount - read);
                if (n == 0)
                {
                    break;
                }

                read += n;
            }

            if (read < count)
            {
                return false;
            }

            _window = read == amount ? data : data[..read];
            _windowStart = _offset;
            return true;
        }

        private static int VintLength(byte first)
        {
            byte mask = 0x80;
            var length = 1;
            while (length <= 8 && (first & mask) == 0)
            {
                mask >>= 1;
                length++;
            }

            return first == 0 ? 0 : length;
        }
    }

    private static readonly UTF8Encoding Utf8 = new(encoderShouldEmitUTF8Identifier: false, throwOnInvalidBytes: true);
    private static readonly Encoding Latin1 = Encoding.Latin1;
}
