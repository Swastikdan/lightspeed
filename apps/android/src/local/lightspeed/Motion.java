package local.lightspeed;

import android.animation.TimeInterpolator;
import android.animation.ValueAnimator;
import android.content.Context;
import android.graphics.*;
import android.transition.*;
import android.view.*;
import android.view.animation.*;
import android.widget.TextView;

// Every animation uses the framework animators, so the system "remove animations"
// setting turns them off without a separate preference.
final class Motion {
  static final TimeInterpolator EASE = new PathInterpolator(0.2f, 0f, 0f, 1f);

  private Motion() {}

  // Resize the surrounding card while a row appears or disappears.
  static void reveal(View view, boolean show) {
    int next = show ? View.VISIBLE : View.GONE;
    if (view.getVisibility() == next) return;
    ViewGroup parent = (ViewGroup) view.getParent();
    if (parent != null && parent.isLaidOut() && parent.isShown()) {
      TransitionSet set =
          new TransitionSet()
              .addTransition(new ChangeBounds())
              .addTransition(new Fade())
              .setOrdering(TransitionSet.ORDERING_TOGETHER);
      set.setDuration(240).setInterpolator(EASE);
      TransitionManager.beginDelayedTransition(parent, set);
    }
    view.setVisibility(next);
  }

  static void text(TextView view, CharSequence value) {
    if (value.toString().contentEquals(view.getText())) return;
    view.setText(value);
    if (!view.isShown()) return;
    view.setAlpha(0.2f);
    view.animate().alpha(1f).setDuration(220).setInterpolator(EASE).start();
  }

  static void enter(View page, float offset) {
    page.animate().cancel();
    page.setAlpha(0f);
    page.setTranslationX(offset);
    page.setVisibility(View.VISIBLE);
    page.animate().alpha(1f).translationX(0f).setDuration(260).setInterpolator(EASE).start();
  }

  static void leave(View page) {
    page.animate().cancel();
    page.setAlpha(1f);
    page.setTranslationX(0f);
    page.setVisibility(View.GONE);
  }

  // Rings spread from the connection icon only while sharing is on and visible.
  static final class Pulse extends View {
    private static final int RINGS = 3;
    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final float inner;
    private final int color;
    private ValueAnimator clock;
    private boolean active, visible;
    private float phase;

    Pulse(Context context, int color, float inner) {
      super(context);
      this.color = color;
      this.inner = inner;
      paint.setStyle(Paint.Style.STROKE);
      paint.setStrokeWidth(Math.max(2f, inner / 18f));
    }

    void setActive(boolean value) {
      if (active == value) return;
      active = value;
      sync();
    }

    @Override
    public void onVisibilityAggregated(boolean isVisible) {
      super.onVisibilityAggregated(isVisible);
      visible = isVisible;
      sync();
    }

    private void sync() {
      boolean run = active && visible && ValueAnimator.areAnimatorsEnabled();
      if (run && clock == null) {
        clock = ValueAnimator.ofFloat(0f, 1f);
        clock.setDuration(3600);
        clock.setInterpolator(new LinearInterpolator());
        clock.setRepeatCount(ValueAnimator.INFINITE);
        clock.addUpdateListener(
            a -> {
              phase = (float) a.getAnimatedValue();
              invalidate();
            });
        clock.start();
      } else if (!run && clock != null) {
        clock.cancel();
        clock = null;
      }
      invalidate();
    }

    @Override
    protected void onDraw(Canvas canvas) {
      if (!active) return;
      float outer = Math.min(getWidth(), getHeight()) / 2f - paint.getStrokeWidth();
      for (int i = 0; i < RINGS; i++) {
        // A still ring pattern remains when animations are turned off.
        float at = clock == null ? (i + 1f) / (RINGS + 1) : (phase + (float) i / RINGS) % 1f;
        paint.setColor(color);
        paint.setAlpha(Math.round(90 * (1f - at)));
        canvas.drawCircle(getWidth() / 2f, getHeight() / 2f, inner + (outer - inner) * at, paint);
      }
    }
  }

  // A rounded bar for one or two links, with a moving band while the size is unknown.
  static final class Bar extends View {
    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Path clip = new Path();
    private final int track, primary, secondary;
    private ValueAnimator fill, band;
    private float first, second, position;
    private boolean busy, visible;

    Bar(Context context, int track, int primary, int secondary) {
      super(context);
      this.track = track;
      this.primary = primary;
      this.secondary = secondary;
    }

    void set(float primaryShare, float secondaryShare) {
      busy = false;
      sync();
      float fromFirst = first, fromSecond = second;
      float toFirst = Math.max(0f, Math.min(1f, primaryShare));
      float toSecond = Math.max(0f, Math.min(1f - toFirst, secondaryShare));
      if (fill != null) fill.cancel();
      // A new transfer starts empty instead of running backwards.
      if (!isShown() || toFirst + toSecond < fromFirst + fromSecond) {
        first = toFirst;
        second = toSecond;
        invalidate();
        return;
      }
      fill = ValueAnimator.ofFloat(0f, 1f);
      fill.setDuration(260);
      fill.setInterpolator(EASE);
      fill.addUpdateListener(
          a -> {
            float t = (float) a.getAnimatedValue();
            first = fromFirst + (toFirst - fromFirst) * t;
            second = fromSecond + (toSecond - fromSecond) * t;
            invalidate();
          });
      fill.start();
    }

    void setBusy() {
      if (fill != null) fill.cancel();
      busy = true;
      first = second = 0f;
      sync();
    }

    @Override
    public void onVisibilityAggregated(boolean isVisible) {
      super.onVisibilityAggregated(isVisible);
      visible = isVisible;
      sync();
    }

    private void sync() {
      boolean run = busy && visible && ValueAnimator.areAnimatorsEnabled();
      if (run && band == null) {
        band = ValueAnimator.ofFloat(-0.35f, 1f);
        band.setDuration(1200);
        band.setRepeatCount(ValueAnimator.INFINITE);
        band.addUpdateListener(
            a -> {
              position = (float) a.getAnimatedValue();
              invalidate();
            });
        band.start();
      } else if (!run && band != null) {
        band.cancel();
        band = null;
      }
      invalidate();
    }

    @Override
    protected void onDraw(Canvas canvas) {
      float w = getWidth(), h = getHeight();
      clip.rewind();
      clip.addRoundRect(0, 0, w, h, h / 2, h / 2, Path.Direction.CW);
      canvas.clipPath(clip);
      paint.setColor(track);
      canvas.drawRect(0, 0, w, h, paint);
      paint.setColor(primary);
      if (busy) {
        float start = band == null ? 0.325f : position;
        canvas.drawRoundRect(start * w, 0, (start + 0.35f) * w, h, h / 2, h / 2, paint);
        return;
      }
      canvas.drawRect(0, 0, first * w, h, paint);
      paint.setColor(secondary);
      canvas.drawRect(first * w, 0, (first + second) * w, h, paint);
    }
  }
}
