import Foundation
import Store
import SwiftUI
import TermUI
import UIKit
import XCTest
@testable import TermApp

final class CalmSurfacesUnificationTests: XCTestCase {
    // MARK: - Smoked Carbon Surface Tokens

    func testSmokedCarbonPaletteTokensInDarkAndLightThemes() throws {
        let darkPalette = ProDesign.Palette(theme: .appleProDark)
        XCTAssertTrue(darkPalette.isDark)
        XCTAssertEqual(try hexRGB(of: darkPalette.surfaceCanvas), "#0C0E11")
        XCTAssertEqual(try hexRGB(of: darkPalette.cardFill), "#13161B")

        let lightPalette = ProDesign.Palette(theme: .light)
        XCTAssertFalse(lightPalette.isDark)
        XCTAssertNotEqual(try hexRGB(of: lightPalette.surfaceCanvas), "#0C0E11")
    }

    // MARK: - KeyListView Compact Row Subtitles

    func testKeyListRowSubtitleFormatsDeviceOnlyAndICloudSyncStates() {
        let enclaveKey = StoredKey(
            name: "iPhone Enclave",
            type: .secureEnclaveP256,
            publicKey: "ecdsa-sha2-nistp256 AAAA...",
            isEncrypted: false,
            syncsViaICloud: false
        )
        XCTAssertEqual(KeyListView.keyTypeDisplayName(for: .secureEnclaveP256), "Secure Enclave P-256")
        XCTAssertEqual(KeyListView.rowSubtitle(for: enclaveKey), "Secure Enclave P-256 · Device only")

        let localEd25519 = StoredKey(
            name: "Prod Deploy",
            type: .ed25519,
            publicKey: "ssh-ed25519 AAAA...",
            isEncrypted: true,
            syncsViaICloud: false
        )
        XCTAssertEqual(KeyListView.rowSubtitle(for: localEd25519), "ed25519")

        let syncedEd25519 = StoredKey(
            name: "Personal Synced",
            type: .ed25519,
            publicKey: "ssh-ed25519 AAAA...",
            isEncrypted: false,
            syncsViaICloud: true
        )
        XCTAssertEqual(KeyListView.rowSubtitle(for: syncedEd25519), "ed25519 · iCloud Keychain")

        let syncedRSA = StoredKey(
            name: "Legacy Jump",
            type: .rsa,
            publicKey: "ssh-rsa AAAA...",
            isEncrypted: false,
            syncsViaICloud: true
        )
        XCTAssertEqual(KeyListView.rowSubtitle(for: syncedRSA), "rsa · iCloud Keychain")
    }

    // MARK: - WelcomeSheetView Modern Capability Copy

    func testWelcomeSheetPagesCoverModernCapabilities() {
        let pages = WelcomeSheetView.pages
        XCTAssertEqual(pages.count, 3)

        for (index, page) in pages.enumerated() {
            XCTAssertEqual(page.id, index)
            XCTAssertFalse(page.title.isEmpty)
            XCTAssertFalse(page.subtitle.isEmpty)
            XCTAssertFalse(page.highlights.isEmpty)
        }

        let allText = pages
            .flatMap { page in
                [page.eyebrow, page.title, page.subtitle]
                    + page.highlights.flatMap { [$0.title, $0.detail] }
            }
            .joined(separator: "\n")

        XCTAssertTrue(allText.localizedCaseInsensitiveContains("VNC Remote Desktop"))
        XCTAssertTrue(allText.localizedCaseInsensitiveContains("display matching"))
        XCTAssertTrue(allText.localizedCaseInsensitiveContains("trackpad gestures"))
        XCTAssertTrue(allText.localizedCaseInsensitiveContains("Git Worktree"))
        XCTAssertTrue(allText.localizedCaseInsensitiveContains("Voice Dictation"))
        XCTAssertTrue(allText.localizedCaseInsensitiveContains("Interactive Questions"))
        XCTAssertTrue(allText.localizedCaseInsensitiveContains("GitHub PR"))
        XCTAssertTrue(allText.localizedCaseInsensitiveContains("iPhone, iPad & Mac"))
    }

    // MARK: - ProPaywallView Modern Capability Copy

    func testProPaywallFeaturesAndHeroSubtitleCoverModernCapabilities() {
        let features = ProPaywallView.featureDescriptors
        XCTAssertGreaterThanOrEqual(features.count, 6)

        let combined = features
            .flatMap { [$0.title, $0.subtitle] }
            .joined(separator: "\n")

        XCTAssertTrue(combined.localizedCaseInsensitiveContains("VNC Remote Desktop"))
        XCTAssertTrue(combined.localizedCaseInsensitiveContains("display matching"))
        XCTAssertTrue(combined.localizedCaseInsensitiveContains("trackpad gestures"))
        XCTAssertTrue(combined.localizedCaseInsensitiveContains("Git worktrees"))
        XCTAssertTrue(combined.localizedCaseInsensitiveContains("voice dictation"))
        XCTAssertTrue(combined.localizedCaseInsensitiveContains("interactive agent questions"))
        XCTAssertTrue(combined.localizedCaseInsensitiveContains("GitHub PR"))
        XCTAssertTrue(combined.localizedCaseInsensitiveContains("iPhone, iPad & Mac"))

        let trialHero = ProPaywallView.heroSubtitle(isTrialEligible: true)
        XCTAssertTrue(trialHero.contains("7-day free trial"))
        XCTAssertTrue(trialHero.contains("iPhone, iPad & Mac"))

        let nonTrialHero = ProPaywallView.heroSubtitle(isTrialEligible: false)
        XCTAssertFalse(nonTrialHero.localizedCaseInsensitiveContains("trial"))
        XCTAssertTrue(nonTrialHero.contains("iPhone, iPad & Mac"))
    }

    // MARK: - Helpers

    private func hexRGB(of color: SwiftUI.Color) throws -> String {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        let traitCollection = UITraitCollection(userInterfaceStyle: .dark)
        let resolved = UIColor(color).resolvedColor(with: traitCollection)
        XCTAssertTrue(resolved.getRed(&r, green: &g, blue: &b, alpha: &a))
        return String(
            format: "#%02X%02X%02X",
            Int((r * 255).rounded()),
            Int((g * 255).rounded()),
            Int((b * 255).rounded())
        )
    }
}
