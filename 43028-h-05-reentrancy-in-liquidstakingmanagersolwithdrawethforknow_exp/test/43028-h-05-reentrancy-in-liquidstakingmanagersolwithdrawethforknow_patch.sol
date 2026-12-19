// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): withdrawETHForKnot
// is nonReentrant and writes bannedBLSPublicKeys before rawExecute, as Stakehouse
// shipped after H-05. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/43028-h-05-reentrancy-in-liquidstakingmanagersolwithdrawethforknow.sol";

/// Honest node runner: withdraws once and does not re-enter from receive().
contract HonestRunner {
    LiquidStakingManager public manager;
    bytes public knot;

    constructor(LiquidStakingManager _manager, bytes memory _knot) {
        manager = _manager;
        knot = _knot;
    }

    function withdraw() external {
        manager.withdrawETHForKnot(address(this), knot);
    }

    receive() external payable {}
}

// Patch verification for finding 43028 (withdrawETHForKnot reentrancy).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/43028-h-05-reentrancy-in-liquidstakingmanagersolwithdrawethforknow_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding43028PatchTest is Test {
    /// Same Exploit, patched manager: receive() re-enters, nonReentrant rejects
    /// the second withdraw, and the whole run is rolled back. The wallet keeps
    /// the 8 ETH that backs both knots.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.deal(address(e.wallet()), 8 ether);
        assertEq(address(e.wallet()).balance, 8 ether, "two knots funded");
        assertEq(address(e.runner()).balance, 0, "runner starts empty");

        vm.expectRevert(bytes("Failed to execute"));
        e.run();

        assertEq(address(e.wallet()).balance, 8 ether, "wallet still holds both refunds");
        assertEq(address(e.runner()).balance, 0, "runner extracted nothing");
        assertFalse(e.manager().isBLSPublicKeyBanned(e.knot1()), "revert undoes the ban");
        assertFalse(e.manager().isBLSPublicKeyBanned(e.knot2()), "second knot still live and backed");

        emit log_named_uint("wallet after blocked attack", address(e.wallet()).balance);
        emit log_named_uint("runner after blocked attack", address(e.runner()).balance);
    }

    /// An honest node runner can still withdraw 4 ETH for one unstaked knot.
    /// The other knot's 4 ETH stays in the wallet.
    function test_patched_honestWithdrawPaysFour() public {
        MockAccountManager am = new MockAccountManager();
        OwnableSmartWallet wallet = new OwnableSmartWallet();
        LiquidStakingManager mgr = new LiquidStakingManager(am, wallet);
        wallet.setOwner(address(mgr));
        bytes memory k1 = bytes("publicKeys1");
        bytes memory k2 = bytes("publicKeys2");
        HonestRunner runner = new HonestRunner(mgr, k1);
        mgr.seedKnots(address(runner), k1, k2);
        vm.deal(address(wallet), 8 ether);

        runner.withdraw();

        assertEq(address(runner).balance, 4 ether, "fair refund paid");
        assertEq(address(wallet).balance, 4 ether, "second knot's 4 ETH stays");
        assertTrue(mgr.isBLSPublicKeyBanned(k1), "withdrawn knot is banned");
        assertFalse(mgr.isBLSPublicKeyBanned(k2), "other knot stays registered");

        emit log_named_uint("honest runner balance", address(runner).balance);
        emit log_named_uint("wallet after honest withdraw", address(wallet).balance);
    }
}
