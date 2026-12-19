// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): KeeperFactory.settle
// reverts when ids.length == 0, the check Perennial shipped in perennial-v2#167.
// Everything else is the vulnerable file, including Exploit.run().
import {
    Exploit,
    DSU,
    EthFeed,
    FeePot,
    KeeperFactory,
    KeeperFactoryInvalidSettleError,
    IMarket,
    MockKeeperOracle
} from "../patch/src/test/28951-h-4-attacker-can-call-keeperfactorysettle-with-empty-arrays.sol";

// Patch verification for finding 28951 (KeeperFactory.settle pays on empty arrays).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/28951-h-4-attacker-can-call-keeperfactorysettle-with-empty-arrays_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract Finding28951PatchTest is Test {
    /// Same attack, patched factory: the first empty settle reverts, so run()
    /// rolls back and the caller is paid nothing. A pot funded outside that
    /// call also keeps its 35 DSU.
    function test_patched_exploitBlocked() public {
        vm.fee(7);
        Exploit e = new Exploit();
        uint256 beforeBal = e.dsu().balanceOf(address(this));

        vm.expectRevert(KeeperFactoryInvalidSettleError.selector);
        e.run();

        assertEq(e.stolenAmount(), 0, "nothing recorded as stolen");
        assertEq(e.dsu().balanceOf(address(this)), beforeBal, "caller received nothing");
        assertEq(e.factory().accountsSettled(), 0, "no account was settled");
        assertEq(e.factory().lastFee(), 0, "keep did not pay");
        assertEq(e.dsu().balanceOf(address(e.pot())), 0, "funding inside run() rolled back");

        DSU dsu = e.dsu();
        FeePot pot = e.pot();
        KeeperFactory factory = e.factory();
        dsu.mint(address(pot), 35e18);
        bytes32[] memory ids = new bytes32[](0);
        IMarket[] memory markets = new IMarket[](0);
        uint256[] memory versions = new uint256[](0);
        uint256[] memory maxCounts = new uint256[](0);
        vm.expectRevert(KeeperFactoryInvalidSettleError.selector);
        factory.settle(ids, markets, versions, maxCounts);

        emit log_named_decimal_uint("pot DSU after empty settle", e.dsu().balanceOf(address(e.pot())), 18);
        emit log_named_decimal_uint("caller DSU", e.dsu().balanceOf(address(this)), 18);
        emit log_named_uint("accounts settled", e.factory().accountsSettled());
        emit log_named_decimal_uint("last fee", e.factory().lastFee(), 18);
        assertEq(e.dsu().balanceOf(address(e.pot())), 35e18, "fee pot kept the 35 DSU");
        assertEq(e.dsu().balanceOf(address(this)), beforeBal, "still nothing paid out");
        assertEq(e.factory().accountsSettled(), 0, "still no settlement");
        assertEq(e.factory().lastFee(), 0, "still unpaid");
    }

    /// A one-id settle still runs the oracle callback and pays the caller one fee.
    function test_patched_honestSettleStillPays() public {
        vm.fee(7);
        DSU dsu = new DSU();
        EthFeed feed = new EthFeed();
        FeePot pot = new FeePot(dsu);
        KeeperFactory factory = new KeeperFactory(dsu, feed, pot);
        dsu.mint(address(pot), 35e18);

        MockKeeperOracle oracle = new MockKeeperOracle(factory);
        bytes32 id = bytes32(uint256(1));
        factory.registerOracle(id, address(oracle));
        bytes32[] memory oneId = new bytes32[](1);
        oneId[0] = id;
        IMarket[] memory oneMarket = new IMarket[](1);
        oneMarket[0] = IMarket(address(0xBEEF));
        uint256[] memory oneVersion = new uint256[](1);
        oneVersion[0] = 7;
        uint256[] memory oneCount = new uint256[](1);
        oneCount[0] = 1;

        factory.settle(oneId, oneMarket, oneVersion, oneCount);
        emit log_named_decimal_uint("pot left after honest settle", dsu.balanceOf(address(pot)), 18);
        emit log_named_decimal_uint("honest keeper DSU", dsu.balanceOf(address(this)), 18);
        emit log_named_uint("accounts settled", factory.accountsSettled());
        assertEq(factory.accountsSettled(), 1, "honest settle did the callback");
        assertEq(dsu.balanceOf(address(this)), 7e18, "honest keeper received one fee");
        assertEq(dsu.balanceOf(address(pot)), 28e18, "the rest of the pot stayed");
        assertEq(factory.lastFee(), 7e18, "same fee schedule");
    }
}
