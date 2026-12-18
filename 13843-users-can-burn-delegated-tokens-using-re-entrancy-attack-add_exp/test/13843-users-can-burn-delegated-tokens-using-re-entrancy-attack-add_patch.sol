// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SkaleToken._burn calls
// tokensToSend before it reads the locked amount, the reorder SKALE shipped in
// skale-manager#128. Everything else is byte-for-byte the vulnerable file,
// including the Victim, the Exploit and the attack it runs.
import {
    Exploit,
    IERC777Sender,
    ISkaleToken,
    SkaleToken,
    Victim
} from "../patch/src/test/13843-users-can-burn-delegated-tokens-using-re-entrancy-attack-add.sol";

/// An honest tokens-sender: it is notified of the burn and does nothing else.
contract PassiveSender is IERC777Sender {
    ISkaleToken public token;
    uint256 public calls;

    constructor(ISkaleToken _token) {
        token = _token;
    }

    function burn(uint256 amount) external {
        token.burn(amount, "");
    }

    function tokensToSend(address, address, address, uint256, bytes calldata, bytes calldata) external {
        calls++;
    }
}

// Patch verification for finding 13843 (burn callback delegates the tokens being burned).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/13843-users-can-burn-delegated-tokens-using-re-entrancy-attack-add_exp.sol.
//
// Run: forge test --offline -vv
contract Finding13843PatchTest is Test {
    uint256 constant N = 100 ether;

    /// Same attack, patched token: the delegation made in tokensToSend is now seen by the
    /// unlocked check, so the burn reverts and the victim keeps its 100e18.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SkaleToken token = e.token();
        Victim victim = e.victim();

        vm.expectRevert(bytes("Token should be unlocked for burning"));
        e.run();

        // Nothing was burned and nothing stayed delegated: the whole run was rolled back.
        assertEq(token.balanceOf(address(victim)), 0, "run reverted, so the mint inside it is undone too");
        assertEq(token.delegatedOf(address(victim)), 0, "no delegation left behind");
        assertEq(victim.delegatedInCallback(), 0, "callback state rolled back");

        // Replay the attack steps directly, so the victim's 100e18 can be checked after the failed burn.
        token.mint(address(victim), N);
        token.registerSender(address(victim), address(victim));
        vm.expectRevert(bytes("Token should be unlocked for burning"));
        victim.burnAll();
        assertEq(token.balanceOf(address(victim)), N, "victim keeps its 100e18");
        assertEq(token.delegatedOf(address(victim)), 0, "delegation from the callback is rolled back");
    }

    /// Honest burns still work, the holder is still notified, and the lock is still enforced
    /// against tokens that were delegated before the burn.
    function test_patched_burnsUnlockedTokensAndRespectsLock() public {
        SkaleToken token = new SkaleToken();
        PassiveSender holder = new PassiveSender(token);
        token.mint(address(holder), N);
        token.registerSender(address(holder), address(holder));

        holder.burn(40 ether);
        assertEq(token.balanceOf(address(holder)), 60 ether, "40e18 burned");
        assertEq(holder.calls(), 1, "tokensToSend still called");

        token.delegate(address(holder), 30 ether);
        holder.burn(30 ether);
        assertEq(token.balanceOf(address(holder)), 30 ether, "the 30e18 unlocked part burns");

        vm.expectRevert(bytes("Token should be unlocked for burning"));
        holder.burn(1);
        assertEq(token.balanceOf(address(holder)), 30 ether, "the 30e18 delegated part stays");
        assertEq(holder.calls(), 2, "two successful notifications");
    }
}
