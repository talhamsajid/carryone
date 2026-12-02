package app.carryone;

import java.util.Locale;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

public final class OtpDetector {
    private static final Pattern CODE_PATTERN = Pattern.compile("\\b(\\d{4,8})\\b");
    private static final String[] KEYWORDS = new String[]{
            "otp", "code", "pin", "passcode", "verif", "auth", "password", "one-time", "one time", "login", "confirm"
    };

    private OtpDetector() {}

    public static String extract(String body) {
        if (body == null || body.isEmpty()) {
            return null;
        }
        String lower = body.toLowerCase(Locale.US);
        boolean hasKeyword = false;
        for (String kw : KEYWORDS) {
            if (lower.contains(kw)) {
                hasKeyword = true;
                break;
            }
        }
        if (!hasKeyword) {
            return null;
        }
        Matcher m = CODE_PATTERN.matcher(body);
        if (m.find()) {
            return m.group(1);
        }
        return null;
    }
}
