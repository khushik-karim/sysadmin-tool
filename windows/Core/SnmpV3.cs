using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Serialization;

namespace SysAdminTool.Core;

// SNMPv3: пользователь, проверка подлинности и шифрование (USM, RFC 3414, 3826, 7860).

public sealed class SnmpV3
{
    public sealed record Choice(string Id, string Title);
    public static readonly Choice[] Auths = [new("sha1", "SHA-1"), new("sha256", "SHA-256"), new("sha384", "SHA-384"), new("sha512", "SHA-512"), new("md5", "MD5"), new("none", "без проверки")];
    public static readonly Choice[] Privs = [new("aes128", "AES-128"), new("aes256", "AES-256"), new("des", "DES"), new("none", "без шифрования")];

    public string User = "", Auth = "sha1", Priv = "aes128";
    /// <summary>Пароли; в файле настроек зашифрованы ключом учётной записи Windows.</summary>
    public string SecuredAuth = "", SecuredPriv = "";
    [JsonIgnore] public string AuthPass { get => Secret.Unprotect(SecuredAuth); set => SecuredAuth = Secret.Protect(value); }
    [JsonIgnore] public string PrivPass { get => Secret.Unprotect(SecuredPriv); set => SecuredPriv = Secret.Protect(value); }
    /// <summary>Без проверки подлинности шифрования не бывает.</summary>
    [JsonIgnore] public string Cipher => Auth == "none" ? "none" : Priv;

    /// <summary>Длина подписи в сообщении.</summary>
    [JsonIgnore] public int Size => Auth switch { "none" => 0, "sha256" => 24, "sha384" => 32, "sha512" => 48, _ => 12 };
    [JsonIgnore] public int HashSize => Auth switch { "none" => 0, "md5" => 16, "sha1" => 20, "sha256" => 32, "sha384" => 48, _ => 64 };

    public byte[] Hash(byte[] d) => Auth switch { "md5" => MD5.HashData(d), "sha1" => SHA1.HashData(d), "sha256" => SHA256.HashData(d), "sha384" => SHA384.HashData(d), "sha512" => SHA512.HashData(d), _ => [] };
    public byte[] Sign(byte[] d, byte[] key) => (Auth switch
    {
        "md5" => HMACMD5.HashData(key, d), "sha1" => HMACSHA1.HashData(key, d), "sha256" => HMACSHA256.HashData(key, d), "sha384" => HMACSHA384.HashData(key, d), "sha512" => HMACSHA512.HashData(key, d), _ => [],
    })[..Size];

    /// <summary>Текст ошибки или null.</summary>
    [JsonIgnore] public string? Problem =>
        User.Length == 0 ? "Введите имя пользователя SNMPv3"
        : Encoding.UTF8.GetByteCount(User) > 32 ? "Имя пользователя SNMPv3 — не длиннее 32 байт"
        : Auth != "none" && Encoding.UTF8.GetByteCount(AuthPass) < 8 ? "Пароль проверки SNMPv3 — не короче 8 символов"
        : Cipher != "none" && Encoding.UTF8.GetByteCount(PrivPass) < 8 ? "Пароль шифрования SNMPv3 — не короче 8 символов" : null;
}

/// <summary>Защита сообщений одного узла: помнит его номер, часы и ключи.</summary>
public sealed class SnmpUsm(SnmpV3 access)
{
    readonly string _authPass = access.AuthPass, _privPass = access.PrivPass;
    byte[] _engine = [], _authKey = [], _privKey = [];
    long _boots, _time, _at;
    ulong _salt = BitConverter.ToUInt64(RandomNumberGenerator.GetBytes(8));
    // Ключ AES-256 из короткого хеша производители удлиняют двумя способами: пробуем оба, пока устройство не ответит.
    bool _cisco = true, _settled, _rejected;

    public bool Ambiguous => !_settled && _engine.Length > 0 && access.Cipher == "aes256" && access.HashSize < 32;
    public void Flip() { _cisco = !_cisco; Derive(); }

    // ---------- Ключи ----------

    public static byte[] Key(byte[] pass, byte[] engine, SnmpV3 a)
    {
        if (pass.Length == 0) return [];
        var d = new byte[1_048_576];
        for (var i = 0; i < d.Length; i++) d[i] = pass[i % pass.Length];
        var ku = a.Hash(d);
        return a.Hash([.. ku, .. engine, .. ku]);
    }

    void Derive()
    {
        if (access.Auth == "none") return;
        _authKey = Key(Encoding.UTF8.GetBytes(_authPass), _engine, access);
        if (access.Cipher == "none") return;
        _privKey = Key(Encoding.UTF8.GetBytes(_privPass), _engine, access);
        if (access.Cipher == "aes256" && _privKey.Length < 32) _privKey = [.. _privKey, .. _cisco ? Key(_privKey, _engine, access) : access.Hash(_privKey)];
    }

    // ---------- Сообщения ----------

    static byte[] Be(ulong v, int n) => Enumerable.Range(0, n).Select(i => (byte)(v >> (8 * (n - 1 - i)))).ToArray();

    /// <summary>Готовое сообщение. Пока номер узла неизвестен — запрос знакомства без имени и данных.</summary>
    public byte[] Seal(byte[] pdu, int id)
    {
        var known = _engine.Length > 0; var size = known ? access.Size : 0; var cipher = known ? access.Cipher : "none";
        var now = known ? _time + (Environment.TickCount64 - _at) / 1000 : 0;
        var body = known ? pdu : Ber.Tlv(0xA0, [.. Ber.Int(id), .. Ber.Int(0), .. Ber.Int(0), .. Ber.Tlv(0x30, [])]);
        var data = Ber.Tlv(0x30, [.. Ber.Tlv(4, _engine), .. Ber.Tlv(4, []), .. body]); byte[] salted = [];
        if (cipher != "none")
        {
            _salt++;
            salted = cipher == "des" ? [.. Be((ulong)_boots, 4), .. Be(_salt, 4)] : Be(_salt, 8);
            if (cipher == "des") data = [.. data, .. new byte[(8 - data.Length % 8) % 8]];
            data = Ber.Tlv(4, Crypt(data, salted, _boots, now, true));
        }
        var flags = (byte)(4 | (size == 0 ? 0 : 1) | (cipher == "none" ? 0 : 2));
        var head = Ber.Tlv(0x30, [.. Ber.Int(id), .. Ber.Int(65507), .. Ber.Tlv(4, [flags]), .. Ber.Int(3)]);
        var salt = Ber.Tlv(4, salted);
        var usm = Ber.Tlv(0x30, [.. Ber.Tlv(4, _engine), .. Ber.Int(known ? _boots : 0), .. Ber.Int(now), .. Ber.Tlv(4, known ? Encoding.UTF8.GetBytes(access.User) : []), .. Ber.Tlv(4, new byte[size]), .. salt]);
        var msg = Ber.Tlv(0x30, [.. Ber.Int(3), .. head, .. Ber.Tlv(4, usm), .. data]);
        // Подпись стоит перед солью и данными и считается по сообщению с нулями на её месте.
        if (size > 0) access.Sign(msg, _authKey).CopyTo(msg, msg.Length - data.Length - salt.Length - size);
        return msg;
    }

    /// <summary>Разбор ответа. Again — узел сообщил номер или часы, запрос надо повторить. null без Again — чужое, повреждённое или неподписанное.</summary>
    public (Ber.Reader? Pdu, bool Again) Open(byte[] d, int id)
    {
        var top = new Ber.Reader(d, 0, d.Length); var m = top.Expect(0x30);
        if (m.Expect(2).Signed != 3) return default;
        var head = m.Expect(0x30);
        if (head.Expect(2).Signed != id) return default;
        head.Expect(2);
        var flags = head.Expect(4).Unsigned;
        var u = m.Expect(4).Expect(0x30);
        var from = u.Expect(4).Rest.ToArray(); long b = u.Expect(2).Signed, t = u.Expect(2).Signed;
        u.Expect(4);
        var sign = u.Expect(4); var salted = u.Expect(4).Rest.ToArray();
        var verified = false;
        if ((flags & 1) != 0 && access.Auth != "none" && _engine.Length > 0 && from.AsSpan().SequenceEqual(_engine))
        {
            var given = sign.Rest.ToArray();
            if (given.Length != access.Size) return default;
            var z = (byte[])d.Clone(); Array.Clear(z, sign.Position, given.Length);
            if (!CryptographicOperations.FixedTimeEquals(access.Sign(z, _authKey), given)) return default;
            verified = true;
        }
        Ber.Reader scoped;
        if ((flags & 2) != 0)
        {
            if (!verified || access.Cipher == "none") return default;
            var plain = Crypt(m.Expect(4).Rest.ToArray(), salted, b, t, false);
            scoped = new Ber.Reader(plain, 0, plain.Length).Expect(0x30);
        }
        else scoped = m.Expect(0x30);
        scoped.Expect(4); scoped.Expect(4);
        var (tag, pdu) = scoped.Next();
        if (tag == 0xA8) return (null, Report(pdu, from, b, t));
        // Защита ответа не слабее запрошенной.
        if (tag != 0xA2 || access.Auth != "none" && !verified || access.Cipher != "none" && (flags & 2) == 0) return default;
        _settled = true;
        return (pdu, false);
    }

    /// <summary>Служебный ответ: узел сообщает свой номер и часы или объясняет отказ.</summary>
    bool Report(Ber.Reader p, byte[] from, long b, long t)
    {
        p.Expect(2); p.Expect(2); p.Expect(2);
        var oid = p.Expect(0x30).Expect(0x30).Expect(6).ReadOid(); uint[] usm = [1, 3, 6, 1, 6, 3, 15, 1, 1];
        if (oid.Length <= usm.Length || !oid.AsSpan(0, usm.Length).SequenceEqual(usm)) throw new SnmpException("Устройство отклонило запрос SNMPv3");
        switch (oid[usm.Length])
        {
            case 2 or 4:
                if (from.Length == 0 || b < 0 || t < 0) return false;
                _boots = b; _time = t; _at = Environment.TickCount64;
                if (!from.AsSpan().SequenceEqual(_engine)) { _engine = from; Derive(); }
                return true;
            case 1: throw new SnmpException("Устройство не принимает такую защиту. Проверьте, какие проверка и шифрование заданы для этого пользователя");
            case 3: throw new SnmpException($"На устройстве нет пользователя SNMPv3 «{access.User}»");
            case 5: throw new SnmpException("Не подошёл пароль проверки SNMPv3 или выбран другой алгоритм");
            case 6:
                if (Ambiguous && !_rejected) { _rejected = true; Flip(); return true; }
                throw new SnmpException("Не подошёл пароль шифрования SNMPv3 или выбран другой алгоритм");
            default: throw new SnmpException("Устройство отклонило запрос SNMPv3");
        }
    }

    /// <summary>Молчание на первый же защищённый запрос почти всегда означает неверный пароль шифрования.</summary>
    public SnmpException Silence() => new(
        _engine.Length == 0 ? "Устройство не ответило по SNMPv3. Проверьте, что версия 3 на нём включена, а опрос с этого адреса разрешён."
        : !_settled && access.Cipher != "none" ? "Устройство отвечает, но не принимает зашифрованный запрос: скорее всего, не подошёл пароль шифрования или выбран другой алгоритм"
        : "Устройство перестало отвечать по SNMPv3");

    byte[] Crypt(byte[] d, byte[] salted, long b, long t, bool encrypt)
    {
        var des = access.Cipher == "des"; var n = access.Cipher == "aes256" ? 32 : 16;
        if (salted.Length != 8 || _privKey.Length < n || des && d.Length % 8 != 0) throw SnmpException.Bad();
        if (des)
        {
            using var c = DES.Create(); c.Key = _privKey[..8];
            var iv = salted.Select((x, i) => (byte)(x ^ _privKey[8 + i])).ToArray();
            return encrypt ? c.EncryptCbc(d, iv, PaddingMode.None) : c.DecryptCbc(d, iv, PaddingMode.None);
        }
        // CFB-128 поверх ECB: встроенный режим требует длину, кратную блоку.
        using var aes = Aes.Create(); aes.Key = _privKey[..n];
        byte[] prev = [.. Be((uint)b, 4), .. Be((uint)t, 4), .. salted]; var o = new byte[d.Length];
        for (var i = 0; i < d.Length; i += 16)
        {
            var mask = aes.EncryptEcb(prev, PaddingMode.None); var len = Math.Min(16, d.Length - i);
            for (var k = 0; k < len; k++) o[i + k] = (byte)(d[i + k] ^ mask[k]);
            if (len == 16) Array.Copy(encrypt ? o : d, i, prev, 0, 16);
        }
        return o;
    }
}
