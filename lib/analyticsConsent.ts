// Versioned, browser-specific preference. Only an explicit affirmative choice enables analytics.
export const ANALYTICS_CONSENT_COOKIE = "artales_analytics";
export const ANALYTICS_CONSENT_GRANTED = "allowed_v1";
export const ANALYTICS_CONSENT_DENIED = "denied_v1";
export const ANALYTICS_CONSENT_MAX_AGE = 60 * 60 * 24 * 180;

export function hasAnalyticsConsent(cookieHeader: string) {
  return cookieHeader
    .split(";")
    .some(
      (part) =>
        part.trim() ===
        `${ANALYTICS_CONSENT_COOKIE}=${ANALYTICS_CONSENT_GRANTED}`,
    );
}
