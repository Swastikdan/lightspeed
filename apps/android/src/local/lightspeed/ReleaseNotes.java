package local.lightspeed;

import java.util.ArrayList;
import java.util.Locale;

final class ReleaseNotes {
  static String summary(String notes) {
    if (notes == null || notes.isEmpty()) return "";
    ArrayList<String> items = new ArrayList<>();
    int length = 0;
    for (String raw : notes.split("\\r?\\n")) {
      String line = raw.trim();
      if (line.startsWith("#") || line.startsWith("[Pull request #")) continue;
      String plain =
          line.replaceFirst("^[-*+]\\s+", "")
              .replaceAll("\\[([^\\]]+)\\]\\([^)]+\\)", "$1")
              .replace("**", "")
              .replace("__", "")
              .replace("`", "");
      String lower = plain.toLowerCase(Locale.ROOT);
      if (plain.isEmpty() || lower.equals("what's new") || lower.equals("what’s new")) continue;
      int end = plain.indexOf(". ");
      String item = end < 0 ? plain : plain.substring(0, end + 1);
      if (item.length() > 220) continue;
      length += item.length();
      if (length > 220) break;
      items.add("• " + item);
      if (items.size() == 3) break;
    }
    return String.join("\n", items);
  }
}
