import XCTest
@testable import Helm

/// The keychain group and service come from each target's Info.plist, filled from build settings,
/// so no team or bundle prefix is written in code. These check that the build filled them in.
final class KeychainSettingTests: XCTestCase {
    func testAppCarriesTheGroupAndServiceForItsBundleID() throws {
        let id = try XCTUnwrap(Bundle.main.bundleIdentifier)
        let group = try XCTUnwrap(SharedKeychain.accessGroup)
        XCTAssertTrue(group.hasSuffix(id + ".shared"), "group should end with the app's id plus .shared")
        XCTAssertEqual(SharedKeychain.service, id + ".credentials")
    }

    func testTheWidgetExtensionCarriesTheSameValues() throws {
        let plugins = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        let widgets = try XCTUnwrap(Bundle(url: plugins.appendingPathComponent("HelmWidgets.appex")))
        XCTAssertEqual(SharedKeychain.setting(SharedKeychain.groupKey, suffix: ".helm.shared", in: widgets),
                       SharedKeychain.accessGroup)
        XCTAssertEqual(SharedKeychain.setting(SharedKeychain.serviceKey, suffix: ".helm.credentials", in: widgets),
                       SharedKeychain.service)
    }

    func testOnlyAnExpandedValueWithTheSuffixIsUsable() {
        let suffix = ".helm.shared"
        XCTAssertEqual(SharedKeychain.usable("A1B2C3D4E5.com.example.jordan.helm.shared", suffix: suffix),
                       "A1B2C3D4E5.com.example.jordan.helm.shared")
        XCTAssertNil(SharedKeychain.usable(nil, suffix: suffix))
        XCTAssertNil(SharedKeychain.usable(42, suffix: suffix))
        XCTAssertNil(SharedKeychain.usable("", suffix: suffix))
        XCTAssertNil(SharedKeychain.usable(".helm.shared", suffix: suffix))
        XCTAssertNil(SharedKeychain.usable("$(AppIdentifierPrefix)$(HELM_BUNDLE_PREFIX).helm.shared", suffix: suffix))
        XCTAssertNil(SharedKeychain.usable("com.example.jordan.helm.other", suffix: suffix))
    }
}
