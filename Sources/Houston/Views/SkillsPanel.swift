import HoustonChatUI
import HoustonChatEngine
import SwiftUI

/// Floating card over the terminal listing the skills a session can use.
///
/// Houston's bundled mission skills lead under their own label; everything
/// else follows alphabetically. Each row's play button runs the skill
/// immediately (`/name` + Return); clicking anywhere else pushes a detail
/// page inside the card with a fuller explanation and action controls.
struct SkillsPanel: View {
    let skills: [Skill]
    /// Executes the skill now — `/name` with a Return.
    let onRun: (Skill) -> Void
    /// Types `/name ` and leaves the prompt to the user (for arguments).
    let onInsert: (Skill) -> Void

    /// The pushed detail page, when a skill is open.
    @State private var selected: Skill?

    private var houstonSkills: [Skill] {
        // Lifecycle order, not alphabetical.
        HoustonSkills.names.compactMap { name in
            skills.first { $0.name == name }
        }
    }

    private var otherSkills: [Skill] {
        skills.filter { !HoustonSkills.isHouston($0.name) }
    }

    var body: some View {
        Group {
            if let selected {
                SkillDetail(
                    skill: selected,
                    onBack: {
                        withAnimation(Theme.quick) { self.selected = nil }
                    },
                    onRun: { onRun(selected) },
                    onInsert: { onInsert(selected) }
                )
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                // Plain fade: a move-edge here also fires when the whole
                // panel is inserted, making the sheet slide in from the left.
                list
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(maxHeight: .infinity, alignment: .top)
        // Flat on the sheet's background; clipped so the pushed detail
        // page's slide transition can't escape the strip.
        .clipped()
    }

    private var list: some View {
        // The sheet's controls bar already says SKILLS — no second title.
        Group {
            if skills.isEmpty {
                emptyState
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 6) {
                        if !houstonSkills.isEmpty {
                            sectionLabel("COMES WITH HOUSTON")
                            ForEach(houstonSkills) { skill in
                                row(skill)
                            }
                        }
                        if !otherSkills.isEmpty {
                            sectionLabel("YOUR SKILLS")
                            ForEach(otherSkills) { skill in
                                row(skill)
                            }
                        }
                    }
                    .padding(.top, 2)
                    .padding(.bottom, 12)
                }
            }
        }
    }

    private func row(_ skill: Skill) -> some View {
        SkillRow(
            skill: skill,
            onRun: { onRun(skill) },
            onOpen: {
                withAnimation(Theme.quick) { selected = skill }
            }
        )
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .sectionLabelStyle()
            .padding(.leading, 2)
            .padding(.top, 8)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Text("No skills found")
                .font(Theme.Fonts.bodyMedium)
                .foregroundStyle(Theme.foreground)
            Text("Skills live in ~/.claude/skills — one folder per skill with a SKILL.md inside.")
                .font(Theme.Fonts.body)
                .foregroundStyle(Theme.mutedForeground)
                .multilineTextAlignment(.center)
            HoustonButton(title: "Open Skills Folder", variant: .outline, size: .sm) {
                Actions.openFolder(path: "~/.claude/skills".expandingTildePath)
            }
            .padding(.top, 8)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One list row: play on the left runs the skill, the rest pushes detail.
private struct SkillRow: View {
    let skill: Skill
    let onRun: () -> Void
    let onOpen: () -> Void
    @State private var hovered = false
    @State private var playHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onRun) {
                SVGIcon(name: "rocket", size: 12)
                    .foregroundStyle(playHovered ? Theme.foreground : Theme.mutedForeground)
                    .frame(width: Theme.Control.xs, height: Theme.Control.xs)
                    .background(
                        // Resting on the chip wash, stepping to the
                        // control tint under the pointer — rowSelected was
                        // indistinguishable on an already-tinted row.
                        RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                            .fill(playHovered ? Theme.controlHovered : Theme.controlChip)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { playHovered = $0 }
            .help("Run /\(skill.name) now")

            Button(action: onOpen) {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("/" + skill.name)
                            .font(Theme.Fonts.bodyMedium)
                            .foregroundStyle(Theme.foreground)
                            .lineLimit(1)
                        if !skill.description.isEmpty {
                            Text(skill.description)
                                .font(Theme.Fonts.secondary)
                                .foregroundStyle(Theme.mutedForeground)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    if hovered {
                        LucideIcon("chevron-right", size: 14)
                            .foregroundStyle(Theme.mutedForeground)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .padding(.vertical, 8)
        // The muted item row: a quiet wash at radius md, the hover wash
        // layered on top.
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .fill(Theme.attachedWellFill)
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                        .fill(hovered ? Theme.rowHovered : .clear)
                )
        )
        .onHover { hovered = $0 }
    }
}

/// The pushed page: what the skill does, plus the ways to fire it.
private struct SkillDetail: View {
    let skill: Skill
    let onBack: () -> Void
    let onRun: () -> Void
    let onInsert: () -> Void
    @State private var backHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // A ghost xs button; its 6pt gutter lands the glyph on the
            // page's 16pt margin.
            Button(action: onBack) {
                HStack(spacing: 4) {
                    LucideIcon("chevron-left", size: 12)
                    Text("Skills")
                        .font(Theme.Fonts.secondaryMedium)
                }
            }
            .buttonStyle(HoustonButtonStyle(
                variant: .ghost, size: .xs, hovered: backHovered, hasIcon: true
            ))
            .onHover { backHovered = $0 }
            .padding(.horizontal, 10)
            .padding(.top, 12)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("/" + skill.name)
                        .font(Theme.Fonts.title)
                        .foregroundStyle(Theme.foreground)
                    if HoustonSkills.isHouston(skill.name) {
                        // The badge shape (pill, padding 2 / 8) around the
                        // label type: the 12pt badge text would not fit
                        // beside the title in the sheet.
                        Text("COMES WITH HOUSTON")
                            .font(Theme.Fonts.label)
                            .kerning(Theme.Fonts.labelKerning)
                            .foregroundStyle(Theme.subtleForeground)
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Theme.controlChip))
                    }
                }

                if !skill.description.isEmpty {
                    Text(skill.description)
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let details = HoustonSkills.details(for: skill.name) {
                    Text(details)
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.mutedForeground)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    DetailActionButton(
                        title: "Run Skill", icon: "rocket", variant: .primary, action: onRun
                    )
                    .help("Types /\(skill.name) into the session and runs it")
                    DetailActionButton(title: "Type Command", icon: "text-cursor", action: onInsert)
                        .help("Types /\(skill.name) and leaves the prompt open for arguments")
                }
                .padding(.top, 4)

                LinkButton(title: "Reveal in Finder", size: 12, tint: Theme.mutedForeground) {
                    Actions.openFolder(path: skill.path)
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 16)
        }
    }
}

/// A detail-page action: THE button at the xs size (the sheet is too
/// narrow for two sm buttons side by side). The page's one main action
/// is `.primary`, the other the outline.
private struct DetailActionButton: View {
    let title: String
    let icon: String
    var variant: HoustonButton.Variant = .outline
    let action: () -> Void

    var body: some View {
        // `LucideIcon` falls back to the bundled art, so "rocket" still
        // resolves to Houston's own glyph.
        HoustonButton(title: title, variant: variant, size: .xs, icon: icon, action: action)
    }
}
