package local.lightspeed;

public final class ReleaseNotesBehaviorTest {
  private static void check(boolean condition, String message) {
    if (!condition) throw new AssertionError(message);
  }

  public static void main(String[] args) {
    check(ReleaseNotes.summary(null).isEmpty(), "null notes must return empty string");
    check(ReleaseNotes.summary("").isEmpty(), "empty notes must return empty string");
    check(ReleaseNotes.summary("   \n\r\n  ").isEmpty(), "blank notes must return empty string");
    check(
        ReleaseNotes.summary("# Title\n## What's new\nWhat’s new\n[Pull request #42](https://x)")
            .isEmpty(),
        "headings and PR links only must return empty string");

    String crlf =
        "### Changes\r\n"
            + "- Fixed **crash** on startup. Extra details ignored.\r\n"
            + "* Added [dark mode](https://example.com) with `auto` toggle.\r\n"
            + "+ Improved __speed__.\r\n"
            + "- Fourth item should be omitted.\r\n";
    String expected =
        "• Fixed crash on startup.\n"
            + "• Added dark mode with auto toggle.\n"
            + "• Improved speed.";
    check(
        ReleaseNotes.summary(crlf).equals(expected),
        "CRLF/markdown/item-cap mismatch: " + ReleaseNotes.summary(crlf));

    String longLine = "a".repeat(221);
    check(
        ReleaseNotes.summary(longLine + "\nShort line.").equals("• Short line."),
        "lines over 220 chars should be skipped without blocking shorter lines");

    String combined = "a".repeat(120) + "\n" + "b".repeat(120);
    check(
        ReleaseNotes.summary(combined).equals("• " + "a".repeat(120)),
        "total summary length must stop at 220 chars");

    System.out.println("ReleaseNotesBehaviorTest passed");
  }
}
