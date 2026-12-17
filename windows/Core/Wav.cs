namespace Ten4;

public static class Wav
{
    /// 16-bit PCM WAV at 16 kHz mono → floats.
    public static float[] Read16kMono(string path)
    {
        var bytes = File.ReadAllBytes(path);
        if (bytes.Length < 12 || !bytes.AsSpan(0, 4).SequenceEqual("RIFF"u8)
            || !bytes.AsSpan(8, 4).SequenceEqual("WAVE"u8))
            throw new InvalidDataException("Invalid RIFF/WAVE header");
        var declared = BitConverter.ToUInt32(bytes, 4);
        bool streaming = declared is 0 or uint.MaxValue;
        if (!streaming && (declared < 4 || declared > bytes.Length - 8)) throw new InvalidDataException("Invalid RIFF size");
        int end = streaming ? bytes.Length : (int)declared + 8;
        int pos = 12, rate = 0, channels = 0, bits = 0;
        while (pos <= end - 8)
        {
            var id = System.Text.Encoding.ASCII.GetString(bytes, pos, 4);
            var length = BitConverter.ToUInt32(bytes, pos + 4);
            if (id == "data" && streaming && length is 0 or uint.MaxValue)
                length = (uint)(end - pos - 8);
            if (length + (long)(length & 1) > end - pos - 8) throw new InvalidDataException("Invalid chunk length");
            int size = (int)length;
            if (id == "fmt ")
            {
                if (size < 16) throw new InvalidDataException("Short format chunk");
                var tag = BitConverter.ToUInt16(bytes, pos + 8);
                if (tag == 0xfffe)
                {
                    if (size < 40 || BitConverter.ToUInt16(bytes, pos + 24) < 22
                        || BitConverter.ToUInt16(bytes, pos + 24) > size - 18
                        || BitConverter.ToUInt16(bytes, pos + 26) != 16
                        || new Guid(bytes.AsSpan(pos + 32, 16)) != new Guid("00000001-0000-0010-8000-00aa00389b71"))
                        throw new InvalidDataException("Expected extensible 16-bit PCM");
                }
                else if (tag != 1) throw new InvalidDataException("Expected PCM");
                channels = BitConverter.ToInt16(bytes, pos + 10);
                rate = BitConverter.ToInt32(bytes, pos + 12);
                bits = BitConverter.ToInt16(bytes, pos + 22);
            }
            else if (id == "data")
            {
                if (rate != 16000 || channels != 1 || bits != 16) throw new InvalidDataException($"{path}: {rate} Hz {channels} ch {bits}-bit");
                if ((size & 1) != 0) throw new InvalidDataException("Incomplete sample");
                var n = size / 2;
                var output = new float[n];
                for (int i = 0; i < n; i++) output[i] = BitConverter.ToInt16(bytes, pos + 8 + i * 2) / 32768f;
                return output;
            }
            pos += 8 + size + (size & 1);
        }
        throw new InvalidDataException($"{path}: no data chunk");
    }
}
