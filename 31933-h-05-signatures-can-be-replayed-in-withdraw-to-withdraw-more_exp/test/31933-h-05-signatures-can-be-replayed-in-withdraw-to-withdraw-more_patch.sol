// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): withdraw takes a nonce, the
// signed hash binds it, and the pool checks and consumes the recipient's next nonce, the
// fix Taiko shipped in taiko-mono PR #16611. The Exploit sends the same calldata as before
// (it reaches the old withdraw(address,bytes) selector through IWithdrawV1).
import "../patch/src/test/31933-h-05-signatures-can-be-replayed-in-withdraw-to-withdraw-more.sol";

// Patch verification for finding 31933 (Taiko H-05, withdraw signature replay).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/31933-h-05-signatures-can-be-replayed-in-withdraw-to-withdraw-more_exp.sol.
//
// Run offline: forge test --offline -vv
contract TimelockTokenPoolPatchTest is Test {
    address constant TO = 0x2222222222222222222222222222222222222222;

    /// Same attack, patched pool: the first replayable withdraw call hits no function and
    /// reverts, so the destination gets nothing and the vault keeps all 100 TKO.
    function test_patched_exploitBlocked() public {
        vm.warp(10 days);
        Exploit e = new Exploit();
        Token token = e.token();
        TimelockTokenPool pool = e.pool();
        address vault = pool.sharedVault();
        assertEq(token.balanceOf(vault), 100 ether, "setup: vault holds the grant");

        vm.expectRevert(bytes(""));
        e.run();

        assertEq(token.balanceOf(TO), 0, "destination received nothing");
        assertEq(token.balanceOf(vault), 100 ether, "vault keeps 100 TKO");
        (uint128 withdrawn,,) = pool.recipients(e.SIGNER());
        assertEq(withdrawn, 0, "nothing recorded as withdrawn");
        assertEq(e.firstPaid(), 0);
        assertEq(e.secondPaid(), 0);
    }

    /// The same scenario signed the new way: a nonce-0 signature pays the 40 TKO unlocked,
    /// and replaying it after 30 more TKO unlock reverts with "nonce". A fresh nonce-1
    /// signature from the recipient then pays the 30 TKO.
    function test_patched_signatureWorksOnceThenNeedsNewNonce() public {
        vm.warp(10 days);
        (address recipient, uint256 key) = makeAddrAndKey("grant recipient");
        (Token token, TokenVault vault, TimelockTokenPool pool) = _deployWithGrant(recipient);

        bytes memory sig0 = _sign(key, TO, 0);
        address relayer = address(0x1111111111111111111111111111111111111111);

        vm.prank(relayer);
        pool.withdraw(TO, 0, sig0);
        assertEq(token.balanceOf(TO), 40 ether, "first withdraw pays the 40 unlocked");
        assertEq(pool.withdrawalNonces(recipient), 1, "nonce consumed");

        pool.passTime(recipient, 30);

        // Replay of the same bytes: same nonce is now stale.
        vm.prank(relayer);
        vm.expectRevert(bytes("nonce"));
        pool.withdraw(TO, 0, sig0);

        // Same bytes with the next nonce: the hash changes, recovery yields another
        // address whose nonce does not match.
        vm.prank(relayer);
        vm.expectRevert(bytes("nonce"));
        pool.withdraw(TO, 1, sig0);
        assertEq(token.balanceOf(TO), 40 ether, "replays paid nothing");

        // The recipient authorizes the next withdrawal explicitly.
        vm.prank(relayer);
        pool.withdraw(TO, 1, _sign(key, TO, 1));
        assertEq(token.balanceOf(TO), 70 ether, "new signature pays the 30 newly unlocked");
        assertEq(token.balanceOf(address(vault)), 30 ether, "vault keeps the locked 30");
        assertEq(pool.withdrawalNonces(recipient), 2);
        (uint128 withdrawn,,) = pool.recipients(recipient);
        assertEq(withdrawn, 70 ether);
    }

    /// The old nonce-less entry point is gone for everyone.
    function test_patched_oldSelectorRemoved() public {
        vm.warp(10 days);
        (address recipient,) = makeAddrAndKey("grant recipient");
        (Token token,, TimelockTokenPool pool) = _deployWithGrant(recipient);
        (bool ok,) = address(pool).call(abi.encodeWithSignature("withdraw(address,bytes)", TO, new bytes(65)));
        assertFalse(ok, "withdraw(address,bytes) no longer exists");
        assertEq(token.balanceOf(TO), 0);
    }

    function _deployWithGrant(address recipient)
        internal
        returns (Token token, TokenVault vault, TimelockTokenPool pool)
    {
        token = new Token();
        vault = new TokenVault();
        pool = new TimelockTokenPool(token, address(vault));
        token.mint(address(vault), 100 ether);
        vault.approve(address(token), address(pool), type(uint256).max);
        uint64 t = uint64(block.timestamp);
        pool.grant(
            recipient,
            TimelockTokenPool.Grant({
                amount: uint128(100 ether),
                costPerToken: 0,
                grantStart: 0,
                grantCliff: 0,
                grantPeriod: 0,
                unlockStart: t - 40,
                unlockCliff: 0,
                unlockPeriod: 100
            })
        );
    }

    function _sign(uint256 key, address to, uint256 nonce) internal pure returns (bytes memory) {
        bytes32 hash = keccak256(abi.encodePacked("Withdraw unlocked Taiko token to: ", to, nonce));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, hash);
        return abi.encodePacked(r, s, v);
    }
}
