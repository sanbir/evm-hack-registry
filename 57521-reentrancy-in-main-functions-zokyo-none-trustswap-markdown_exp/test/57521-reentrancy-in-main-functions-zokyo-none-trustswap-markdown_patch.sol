// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LockToken gets a
// nonReentrant guard on lockTokens/withdrawTokens and withdrawTokens clears
// nftMinted[id] before the external transfer and burn, as Team Finance's shipped
// LockToken does. Everything else is the vulnerable file, including the Exploit.
import "../patch/src/test/57521-reentrancy-in-main-functions-zokyo-none-trustswap-markdown.sol";

// Patch verification for AuditVault 57521 (reentrancy in LockToken.withdrawTokens).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/57521-reentrancy-in-main-functions-zokyo-none-trustswap-markdown_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57521PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched LockToken: the reentered withdraw is refused, the attacker
    /// gets only its own 1,000 LOCK back, so the run's `require(stolen == PRINCIPAL)`
    /// reverts and the victim's lock is untouched.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        HookToken token = e.token();
        LockToken locker = e.locker();

        vm.expectRevert(bytes("stolen"));
        e.run();

        // The whole run is rolled back: nothing reached the sink, nothing left the pool.
        assertEq(token.balanceOf(SINK), 0, "sink got nothing");
        assertEq(e.stolen(), 0, "nothing stolen");
        assertEq(token.balanceOf(address(locker)), 0, "no locks were ever made");

        // Replay the attack steps without the final assertions, to see the patched
        // state at the point where the vulnerable run had drained the pool.
        Reenterer r = new Reenterer(token, locker);
        VictimLocker victim = new VictimLocker();
        token.mint(address(r), 1000 ether);
        token.mint(address(victim), 1000 ether);
        uint256 attackerId = r.lock(1000 ether);
        uint256 victimId = victim.approveAndLock(token, address(locker), 1000 ether);
        assertEq(token.balanceOf(address(locker)), 2000 ether, "pool holds both locks");

        r.go();
        assertTrue(r.reentryFailed(), "reentered withdraw was refused");
        assertEq(r.reentryReason(), "ReentrancyGuard: reentrant call", "refused by the guard");
        assertEq(token.balanceOf(address(r)), 1000 ether, "attacker gets only its own deposit");
        assertEq(token.balanceOf(address(locker)), 1000 ether, "victim lock intact");
        assertFalse(locker.nftMinted(attackerId), "attacker lock closed");
        assertTrue(locker.nftMinted(victimId), "victim lock still open");
    }

    /// Honest users still lock and withdraw; a closed lock cannot be withdrawn twice.
    function test_patched_lockAndWithdrawStillWork() public {
        HookToken token = new HookToken();
        NftBurn nft = new NftBurn();
        LockToken locker = new LockToken(token, nft);
        VictimLocker other = new VictimLocker();
        token.mint(address(this), 500 ether);
        token.mint(address(other), 700 ether);

        token.approve(address(locker), type(uint256).max);
        uint256 id = locker.lockTokens(500 ether);
        uint256 otherId = other.approveAndLock(token, address(locker), 700 ether);
        assertEq(id, 1, "first id");
        assertEq(otherId, 2, "second id");
        assertTrue(locker.nftMinted(id), "lock open");
        assertEq(token.balanceOf(address(locker)), 1200 ether, "pool holds both locks");

        locker.withdrawTokens(id);
        assertEq(token.balanceOf(address(this)), 500 ether, "deposit returned");
        assertEq(token.balanceOf(address(locker)), 700 ether, "other lock intact");
        assertFalse(locker.nftMinted(id), "lock closed");
        assertEq(nft.burns(), 1, "lock NFT burned once");

        vm.expectRevert(bytes("not minted"));
        locker.withdrawTokens(id);

        // A later lock after the guard was released works as before.
        uint256 id3 = locker.lockTokens(0);
        assertEq(id3, 3, "guard released after each call");
    }
}

contract Reenterer {
    HookToken public token;
    LockToken public locker;
    uint256 public id;
    bool internal entered;
    bool public reentryFailed;
    string public reentryReason;

    constructor(HookToken _token, LockToken _locker) {
        token = _token;
        locker = _locker;
    }

    function lock(uint256 amount) external returns (uint256) {
        token.approve(address(locker), type(uint256).max);
        id = locker.lockTokens(amount);
        return id;
    }

    function go() external {
        token.arm(1);
        locker.withdrawTokens(id);
    }

    function onTokensReceived() external {
        if (entered) return;
        entered = true;
        try locker.withdrawTokens(id) {}
        catch Error(string memory reason) {
            reentryFailed = true;
            reentryReason = reason;
        }
    }
}
