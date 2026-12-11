// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): executePreApprovedTransaction
// requires txData.nonce == noncePerInvestor[senderInvestor] before it consumes the nonce.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import "../patch/src/test/64270-missing-nonce-validation-in-signature-verification-allows-tr.sol";

// Patch verification for finding 64270 (missing nonce validation in SecuritizeOnRamp).
// The control (the replay succeeds on the original code) is the PoC's own test,
// test/64270-missing-nonce-validation-in-signature-verification-allows-tr_exp.sol.
//
// Run offline: forge test --offline -vv
contract SecuritizeNonceReplayPatchTest is Test {
    /// Same attack, patched on-ramp: the replayed nonce-0 transaction reverts, and the
    /// revert rolls back the whole run, so no DS token is issued twice (or at all).
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        SecuritizeOnRamp onRamp = exploit.onRamp();
        DSToken dsToken = exploit.dsToken();
        MockUSD usdc = exploit.usdc();

        vm.expectRevert(bytes("InvalidEIP712SignatureError"));
        exploit.run();

        assertEq(dsToken.balanceOf(address(exploit)), 0, "no DS issued");
        assertEq(onRamp.noncePerInvestor(address(exploit)), 0, "nonce untouched");
        assertEq(usdc.balanceOf(address(exploit.destination())), 0, "no USDC taken");
    }

    /// The replay alone: after one honest execution, resubmitting the same txData reverts
    /// and leaves the first subscription's result in place (100 DS, nonce 1).
    function test_patched_replayRejectedAfterOneExecution() public {
        (SecuritizeOnRamp onRamp, DSToken dsToken, MockUSD usdc, SubscriptionDestination dest) = _deploy();
        address investor = address(this);
        usdc.mint(investor, 200);
        usdc.approve(address(dest), 200);

        SecuritizeOnRamp.ExecutePreApprovedTransaction memory txData = _tx(investor, dest, 100, 0);
        onRamp.executePreApprovedTransaction(hex"01", txData);
        assertEq(dsToken.balanceOf(investor), 100, "first execution issues 100 DS");
        assertEq(onRamp.noncePerInvestor(investor), 1, "nonce consumed");

        vm.expectRevert(bytes("InvalidEIP712SignatureError"));
        onRamp.executePreApprovedTransaction(hex"01", txData);

        assertEq(dsToken.balanceOf(investor), 100, "no duplicate issuance");
        assertEq(usdc.balanceOf(investor), 100, "second 100 USDC not spent");
        assertEq(onRamp.noncePerInvestor(investor), 1, "nonce unchanged by the replay");
    }

    /// Honest flow still works: consecutive authorizations with nonces 0 and 1 both execute;
    /// a nonce ahead of the stored one is rejected, and the current one (2) then executes.
    function test_patched_sequentialNoncesStillWork() public {
        (SecuritizeOnRamp onRamp, DSToken dsToken, MockUSD usdc, SubscriptionDestination dest) = _deploy();
        address investor = address(this);
        usdc.mint(investor, 300);
        usdc.approve(address(dest), 300);

        onRamp.executePreApprovedTransaction(hex"01", _tx(investor, dest, 100, 0));
        onRamp.executePreApprovedTransaction(hex"01", _tx(investor, dest, 100, 1));
        assertEq(dsToken.balanceOf(investor), 200, "two fresh subscriptions issue 200 DS");
        assertEq(usdc.balanceOf(investor), 100, "200 USDC spent");
        assertEq(onRamp.noncePerInvestor(investor), 2, "nonce advanced twice");

        vm.expectRevert(bytes("InvalidEIP712SignatureError"));
        onRamp.executePreApprovedTransaction(hex"01", _tx(investor, dest, 100, 3));

        onRamp.executePreApprovedTransaction(hex"01", _tx(investor, dest, 100, 2));
        assertEq(dsToken.balanceOf(investor), 300, "third fresh subscription issues 100 DS");
        assertEq(onRamp.noncePerInvestor(investor), 3);
    }

    function _deploy()
        internal
        returns (SecuritizeOnRamp onRamp, DSToken dsToken, MockUSD usdc, SubscriptionDestination dest)
    {
        usdc = new MockUSD();
        dsToken = new DSToken();
        onRamp = new SecuritizeOnRamp();
        dest = new SubscriptionDestination(usdc, dsToken, address(onRamp));
    }

    function _tx(address investor, SubscriptionDestination dest, uint256 amount, uint256 nonce)
        internal
        pure
        returns (SecuritizeOnRamp.ExecutePreApprovedTransaction memory)
    {
        return SecuritizeOnRamp.ExecutePreApprovedTransaction({
            senderInvestor: investor,
            destination: address(dest),
            data: abi.encodeWithSelector(SubscriptionDestination.subscribe.selector, investor, amount),
            nonce: nonce
        });
    }
}
