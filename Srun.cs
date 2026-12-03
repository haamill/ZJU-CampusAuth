using System;
using System.Text;
using System.Security.Cryptography;

public static class Srun
{
    private const string Standard = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    private const string Portal = "LVoJPiCN2R8G90yg+hmFHuacZ1OWMnrsSTXkYpUq/3dlbfKwv6xztjI7DeBE45QA";

    public static string Encode(string json, string challenge)
    {
        uint[] data = Pack(Encoding.UTF8.GetBytes(json), true);
        uint[] key = Pack(Encoding.UTF8.GetBytes(challenge), false);
        if (key.Length < 4) Array.Resize(ref key, 4);

        unchecked
        {
            uint sum = 0;
            uint previous = data[data.Length - 1];
            int rounds = 6 + 52 / data.Length;
            for (int round = 0; round < rounds; round++)
            {
                sum += 0x9E3779B9;
                uint selector = (sum >> 2) & 3;
                for (int i = 0; i < data.Length; i++)
                {
                    uint next = data[(i + 1) % data.Length];
                    uint mix = (previous >> 5) ^ (next << 2);
                    mix += (next >> 3) ^ (previous << 4) ^ (sum ^ next);
                    mix += key[(i & 3) ^ selector] ^ previous;
                    data[i] += mix;
                    previous = data[i];
                }
            }
        }

        byte[] output = new byte[data.Length * 4];
        Buffer.BlockCopy(data, 0, output, 0, output.Length);
        var result = new StringBuilder("{SRBX1}");
        foreach (char c in Convert.ToBase64String(output))
            result.Append(c == '=' ? '=' : Portal[Standard.IndexOf(c)]);
        return result.ToString();
    }

    public static string PasswordDigest(string password, string challenge)
    {
        using (var md5 = new HMACMD5(Encoding.UTF8.GetBytes(challenge)))
            return Hex(md5.ComputeHash(Encoding.UTF8.GetBytes(password)));
    }

    public static string Checksum(string content)
    {
        using (var sha1 = SHA1.Create())
            return Hex(sha1.ComputeHash(Encoding.UTF8.GetBytes(content)));
    }

    private static uint[] Pack(byte[] bytes, bool includeLength)
    {
        var words = new uint[(bytes.Length + 3) / 4 + (includeLength ? 1 : 0)];
        for (int i = 0; i < bytes.Length; i++)
            words[i / 4] |= (uint)bytes[i] << ((i % 4) * 8);
        if (includeLength) words[words.Length - 1] = (uint)bytes.Length;
        return words;
    }

    private static string Hex(byte[] bytes)
    {
        return BitConverter.ToString(bytes).Replace("-", "").ToLowerInvariant();
    }
}
