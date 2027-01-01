import SwiftUI

/// Compact home strip for the day's campaign ask. Copy and the button label come
/// from the remote feed / `app_config`. The whole card is the one Send control, so
/// a tap on the ask records `campaign_prompt_tapped`.
struct CampaignPromptCard: View {
    var content: CampaignPromptCardContent
    var onSend: () -> Void

    var body: some View {
        Button(action: onSend) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    if let eyebrow = content.eyebrow {
                        Text(eyebrow)
                            .font(Theme.body(12, weight: .semibold))
                            .foregroundStyle(Theme.primary)
                            .lineLimit(1)
                    }

                    Text(content.ask)
                        .font(Theme.body(14))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    if let progress = content.progress {
                        Text(progress)
                            .font(Theme.body(11))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                            .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let buttonTitle = content.buttonTitle {
                    Text(buttonTitle)
                        .font(Theme.body(13, weight: .semibold))
                        .foregroundStyle(Theme.onPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Theme.ctaGradient, in: Capsule())
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 1)
        )
        .accessibilityLabel(content.accessibilityLabel)
    }
}

/// Daily Six for '26 ask. The filled button opens compose. "Not today" hides it until tomorrow.
struct SixFor2026HomePromptCard: View {
    var content: SixFor2026HomePromptContent
    var onThank: () -> Void
    var onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(content.eyebrow)
                    .font(Theme.body(12, weight: .semibold))
                    .foregroundStyle(Theme.primary)
                Spacer(minLength: 8)
                Text(content.progress)
                    .font(Theme.body(12, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
            }

            Text(content.person)
                .font(Theme.display(22, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            if !content.detail.isEmpty {
                Text(content.detail)
                    .font(Theme.body(14))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button(action: onThank) {
                Text(content.actionTitle)
                    .font(Theme.body(15, weight: .semibold))
                    .foregroundStyle(Theme.onPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Theme.ctaGradient, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens a thank-you note")

            Button(action: onDismiss) {
                Text(content.dismissTitle)
                    .font(Theme.body(13, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Theme.primary.opacity(0.35), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
    }
}

/// Ordinary post-challenge Home ask. Opens a blank composer with no campaign chrome.
struct Start2027ThankYouPromptCard: View {
    var content: Start2027ThankYouPromptContent
    var onThank: () -> Void
    var onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(content.ask)
                .font(Theme.display(22, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Button(action: onThank) {
                Text(content.actionTitle)
                    .font(Theme.body(15, weight: .semibold))
                    .foregroundStyle(Theme.onPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Theme.ctaGradient, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens a blank thank-you note")

            Button(action: onDismiss) {
                Text(content.dismissTitle)
                    .font(Theme.body(13, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Theme.primary.opacity(0.35), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(content.accessibilityLabel)
    }
}
