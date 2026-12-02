package app.carryone;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;

public final class NotificationId {
    private NotificationId() {}

    public static String fromSbnKey(String sbnKey) {
        return "n_" + sha256Hex(sbnKey != null ? sbnKey : "", 16);
    }

    public static String sanitizePackageKey(String packageName) {
        if (packageName == null || packageName.isEmpty()) {
            return "unknown_pkg";
        }
        return packageName.replaceAll("[^A-Za-z0-9_-]", "_");
    }

    public static String liveMessageKey(long ts, String address, String body) {
        String raw = (address != null ? address : "") + "|" + (body != null ? body : "");
        return "live_" + ts + "_" + sha256Hex(raw, 8);
    }

    private static String sha256Hex(String input, int hexLen) {
        try {
            MessageDigest md = MessageDigest.getInstance("SHA-256");
            byte[] digest = md.digest(input.getBytes(StandardCharsets.UTF_8));
            StringBuilder sb = new StringBuilder(hexLen);
            for (int i = 0; i < digest.length && sb.length() < hexLen; i++) {
                int v = digest[i] & 0xFF;
                sb.append(Character.forDigit((v >>> 4) & 0xF, 16));
                if (sb.length() < hexLen) {
                    sb.append(Character.forDigit(v & 0xF, 16));
                }
            }
            return sb.toString();
        } catch (Exception e) {
            return Integer.toHexString(input.hashCode());
        }
    }
}
