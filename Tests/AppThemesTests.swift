import Foundation
import XCTest

final class AppThemesTests: XCTestCase {
    func testHomeAndPlayerPresetsAreMoreVividThanSecondaryPages() {
        let home = PageThemeConfig.preset(for: .home)
        let player = PageThemeConfig.preset(for: .player)
        let search = PageThemeConfig.preset(for: .search)
        let library = PageThemeConfig.preset(for: .library)
        let details = PageThemeConfig.preset(for: .details)

        XCTAssertGreaterThan(home.intensity, search.intensity)
        XCTAssertGreaterThan(home.intensity, library.intensity)
        XCTAssertGreaterThan(home.intensity, details.intensity)
        XCTAssertGreaterThan(player.intensity, search.intensity)
        XCTAssertLessThan(home.dim, search.dim)
        XCTAssertLessThan(player.dim, details.dim)
    }

    func testPerPageInheritanceAndOverride() {
        var state = AppThemeState(globalSkin: .aquarium)
        XCTAssertEqual(state.resolve(page: .home).skin, .aquarium)
        XCTAssertEqual(state.resolve(page: .player).skin, .aquarium)

        var playerCfg = state.config(for: .player)
        playerCfg.skinOverride = .nightOfKnights
        state.setConfig(playerCfg, for: .player)

        var searchCfg = state.config(for: .search)
        searchCfg.skinOverride = .classic
        state.setConfig(searchCfg, for: .search)

        XCTAssertEqual(state.resolve(page: .home).skin, .aquarium)
        XCTAssertEqual(state.resolve(page: .player).skin, .nightOfKnights)
        XCTAssertEqual(state.resolve(page: .search).skin, .classic)
        XCTAssertFalse(state.resolve(page: .search).active)
        XCTAssertTrue(state.hasAppBackdrop)

        state.resetPage(.player)
        XCTAssertNil(state.config(for: .player).skinOverride)
        XCTAssertEqual(state.resolve(page: .player).skin, .aquarium)
    }

    func testCodableRoundTripAndClamping() throws {
        var state = AppThemeState(globalSkin: .frutigerAero)
        var playerCfg = state.config(for: .player)
        playerCfg.skinOverride = .nightOfKnights
        playerCfg.intensity = 1.6
        playerCfg.dim = 1.4
        playerCfg.blur = -0.2
        playerCfg.parallax = 2.0
        playerCfg.overrideVideoCover = true
        state.setConfig(playerCfg, for: .player)

        let data = try JSONEncoder().encode(state)
        let decoded = AppThemeState.decode(from: data)

        XCTAssertEqual(decoded.globalSkin, .frutigerAero)
        XCTAssertEqual(decoded.config(for: .player).skinOverride, .nightOfKnights)
        XCTAssertEqual(decoded.config(for: .player).intensity, 1.0, accuracy: 0.001)
        XCTAssertEqual(decoded.config(for: .player).dim, 0.95, accuracy: 0.001)
        XCTAssertEqual(decoded.config(for: .player).blur, 0.0, accuracy: 0.001)
        XCTAssertEqual(decoded.config(for: .player).parallax, 1.0, accuracy: 0.001)
        XCTAssertTrue(decoded.config(for: .player).overrideVideoCover)
    }
}
