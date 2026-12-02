package app.carryone;

import android.content.Context;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;

import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;
import java.security.KeyStore;
import java.util.Arrays;

import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

public final class TokenStore {
    public static final class FirebaseConfig {
        public final String apiKey;
        public final String databaseUrl;
        public final String uid;
        public final String email;
        public final String refreshToken;

        public FirebaseConfig(String apiKey, String databaseUrl, String uid, String email, String refreshToken) {
            this.apiKey = apiKey;
            this.databaseUrl = databaseUrl;
            this.uid = uid;
            this.email = email;
            this.refreshToken = refreshToken;
        }
    }

    private static final String KEY_ALIAS = "carryone_firebase_cfg";
    private static final String ANDROID_KEYSTORE = "AndroidKeyStore";
    private static final String TRANSFORMATION = "AES/GCM/NoPadding";
    private static final String PLAIN_FILE = "firebase_config";
    private static final String ENC_FILE = "firebase_config.enc";

    private TokenStore() {}

    public static synchronized FirebaseConfig loadOrProvisionConfig(Context context) {
        File plain = new File(context.getFilesDir(), PLAIN_FILE);
        File enc = new File(context.getFilesDir(), ENC_FILE);
        try {
            if (plain.exists() && plain.length() > 0) {
                String raw = readUtf8(plain).trim();
                FirebaseConfig cfg = parseConfig(raw);
                if (cfg != null) {
                    encryptAndStore(enc, raw);
                }
                secureDelete(plain);
                return cfg;
            }
            if (enc.exists() && enc.length() > 16) {
                String raw = readAndDecrypt(enc);
                return raw != null ? parseConfig(raw) : null;
            }
        } catch (Exception ignored) {
            return null;
        }
        return null;
    }

    public static boolean isProvisioned(Context context) {
        File plain = new File(context.getFilesDir(), PLAIN_FILE);
        File enc = new File(context.getFilesDir(), ENC_FILE);
        return (plain.exists() && plain.length() > 0) || (enc.exists() && enc.length() > 16);
    }

    private static FirebaseConfig parseConfig(String raw) {
        if (raw == null || raw.isEmpty()) {
            return null;
        }
        try {
            JSONObject obj = new JSONObject(raw);
            String apiKey = obj.optString("apiKey", "").trim();
            String databaseUrl = obj.optString("databaseUrl", "").trim();
            while (databaseUrl.endsWith("/")) {
                databaseUrl = databaseUrl.substring(0, databaseUrl.length() - 1);
            }
            String uid = obj.optString("uid", "").trim();
            String email = obj.optString("email", "").trim();
            String refreshToken = obj.optString("refreshToken", "").trim();
            if (apiKey.isEmpty() || databaseUrl.isEmpty() || uid.isEmpty() || refreshToken.isEmpty()) {
                return null;
            }
            return new FirebaseConfig(apiKey, databaseUrl, uid, email, refreshToken);
        } catch (Exception e) {
            return null;
        }
    }

    private static SecretKey getOrCreateKey() throws Exception {
        KeyStore ks = KeyStore.getInstance(ANDROID_KEYSTORE);
        ks.load(null);
        if (ks.containsAlias(KEY_ALIAS)) {
            KeyStore.Entry entry = ks.getEntry(KEY_ALIAS, null);
            if (entry instanceof KeyStore.SecretKeyEntry) {
                return ((KeyStore.SecretKeyEntry) entry).getSecretKey();
            }
        }
        KeyGenerator kg = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE);
        KeyGenParameterSpec spec = new KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT
        )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build();
        kg.init(spec);
        return kg.generateKey();
    }

    private static void encryptAndStore(File target, String raw) throws Exception {
        SecretKey key = getOrCreateKey();
        Cipher cipher = Cipher.getInstance(TRANSFORMATION);
        cipher.init(Cipher.ENCRYPT_MODE, key);
        byte[] iv = cipher.getIV();
        byte[] ciphertext = cipher.doFinal(raw.getBytes(StandardCharsets.UTF_8));

        try (FileOutputStream fos = new FileOutputStream(target, false)) {
            fos.write(iv.length & 0xFF);
            fos.write(iv);
            fos.write(ciphertext);
            fos.getFD().sync();
        }
        target.setReadable(false, false);
        target.setReadable(true, true);
        target.setWritable(false, false);
        target.setWritable(true, true);
    }

    private static String readAndDecrypt(File source) throws Exception {
        byte[] all = readBytes(source);
        int ivLen = all[0] & 0xFF;
        if (ivLen <= 0 || ivLen + 1 >= all.length) {
            return null;
        }
        byte[] iv = Arrays.copyOfRange(all, 1, 1 + ivLen);
        byte[] ciphertext = Arrays.copyOfRange(all, 1 + ivLen, all.length);
        SecretKey key = getOrCreateKey();
        Cipher cipher = Cipher.getInstance(TRANSFORMATION);
        cipher.init(Cipher.DECRYPT_MODE, key, new GCMParameterSpec(128, iv));
        byte[] plain = cipher.doFinal(ciphertext);
        return new String(plain, StandardCharsets.UTF_8).trim();
    }

    private static String readUtf8(File file) throws Exception {
        return new String(readBytes(file), StandardCharsets.UTF_8);
    }

    private static byte[] readBytes(File file) throws Exception {
        try (FileInputStream fis = new FileInputStream(file);
             ByteArrayOutputStream bos = new ByteArrayOutputStream()) {
            byte[] buf = new byte[512];
            int n;
            while ((n = fis.read(buf)) != -1) {
                bos.write(buf, 0, n);
            }
            return bos.toByteArray();
        }
    }

    private static void secureDelete(File file) {
        try {
            long len = file.length();
            if (len > 0 && len < 8192) {
                byte[] zeros = new byte[(int) len];
                try (FileOutputStream fos = new FileOutputStream(file, false)) {
                    fos.write(zeros);
                    fos.getFD().sync();
                }
            }
        } catch (Exception ignored) {
        }
        file.delete();
    }
}
