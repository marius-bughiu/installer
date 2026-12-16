using System;
using System.Formats.Asn1;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;

internal static class ServicingChecks
{
    public static void Run(string runtimeDirectory)
    {
        string notices = File.ReadAllText(Path.Combine(runtimeDirectory, "ThirdPartyNotices.txt"));
        foreach (string required in new[] { "2021 csFastFloat authors", "2012-2016, Yann Collet", "License notice for ICU", "1995-2016 International Business Machines", "Copyright 2006-2011, the V8 project authors" })
        {
            if (!notices.Contains(required, StringComparison.Ordinal))
                throw new InvalidDataException($"Missing installed attribution for {required}.");
        }

        byte[][] retained = Enumerable.Range(1, 24).Select(i => new byte[i * 1024]).ToArray();
        for (int i = 0; i < retained.Length; i++)
            retained[i][0] = (byte)i;
        GC.Collect(2, GCCollectionMode.Forced, blocking: true, compacting: true);
        for (int i = 0; i < retained.Length; i++)
            if (retained[i][0] != i) throw new InvalidDataException("Managed data changed across collection.");
        Console.WriteLine("Verified installed runtime notices and an ordinary compacting collection.");

        if (OperatingSystem.IsWindows())
        {
            using ECDsa key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
            var request = new CertificateRequest("CN=runtime-probe.example", key, HashAlgorithmName.SHA256);
            using X509Certificate2 certificate = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddMinutes(-1), DateTimeOffset.UtcNow.AddDays(1));
            const string localPassword = "in-memory-export";
            for (int i = 0; i < 8; i++)
            {
                byte[] blob = certificate.Export(X509ContentType.Pkcs12, localPassword);
                var reader = new AsnReader(blob, AsnEncodingRules.BER);
                reader.ReadSequence();
                reader.ThrowIfNotEmpty();
                using var imported = new X509Certificate2(blob, localPassword, X509KeyStorageFlags.EphemeralKeySet);
                if (!imported.HasPrivateKey || !imported.RawData.AsSpan().SequenceEqual(certificate.RawData))
                    throw new InvalidDataException("The ephemeral certificate did not round-trip.");
            }
            Console.WriteLine("Verified exact ASN.1 lengths and eight local ECDSA PFX round-trips.");
        }
    }
}
