// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OldBase27689.get_virtual_price
// reverts while remove_liquidity holds `locked`, the check new Curve base pools make.
// Everything else is the vulnerable file, including Exploit and the run it performs.
import "../patch/src/test/27689-read-only-reentrancy-in-meta-pool-with-an-old-base-pool-mixb.sol";

// Patch verification for finding 27689 (old ETH base pool get_virtual_price has no lock).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/27689-read-only-reentrancy-in-meta-pool-with-an-old-base-pool-mixb_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding27689PatchTest is Test {
    /// Same Exploit.run(): the callback's exchange reverts on the lock, so the
    /// inflated price is never stored and run() reverts with "price".
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("price"));
        e.run();
        assertEq(e.stolen(), 0, "nothing stolen");
        assertEq(e.priceUsed(), 0, "inflated price not stored");
        assertEq(address(e.coin()), address(0), "run rolled back");

        // Same numbers on an old pool (guardView false): the view reverts with
        // "locked", the swap pays 0, and the metapool keeps its 1000 coin.
        // The raw call swallows the callback, so the removal itself completes.
        CallbackProbe27689 probe = new CallbackProbe27689();
        probe.attack();
        assertTrue(probe.viewLocked(), "view reverted locked");
        assertEq(probe.callbackOut(), 0, "swap paid 0");
        assertEq(probe.coin().balanceOf(address(probe.meta())), 1000 ether, "metapool keeps 1000");
        assertEq(probe.coin().balanceOf(address(probe)), 0, "caller received nothing");
        assertEq(probe.meta().lastPrice(), 0, "no price stored");
        assertEq(probe.meta().lastOut(), 0, "nothing paid");
        assertFalse(probe.base().locked(), "lock released");
        console2.log("metapool reserve");
        console2.log(probe.coin().balanceOf(address(probe.meta())));
        console2.log("callback out");
        console2.log(probe.callbackOut());
    }

    /// Outside a removal, the patched view still returns D/supply and an honest
    /// exchange pays that rate. A removal with no callback still burns LP and
    /// clears the lock.
    function test_patched_fairExchangeStillWorks() public {
        Cash27689 coin = new Cash27689();
        OldBase27689 base = new OldBase27689(false);
        MetaPool27689 meta = new MetaPool27689(base, coin);
        base.init(1000 ether, 1000 ether, address(this));
        coin.mint(address(meta), 1000 ether);

        assertFalse(base.locked(), "not locked");
        assertEq(base.get_virtual_price(), 1 ether, "fair price");

        uint256 out = meta.exchange(100 ether);
        assertEq(out, 100 ether, "100 LP pays 100");
        assertEq(coin.balanceOf(address(this)), 100 ether, "caller received 100");
        assertEq(coin.balanceOf(address(meta)), 900 ether, "reserve left 900");
        assertEq(meta.lastPrice(), 1 ether, "price used");
        assertEq(base.lpOf(address(this)), 900 ether, "lp debited");
        assertEq(base.supply(), 1000 ether, "supply unchanged by exchange");

        base.remove_liquidity(200 ether, address(0xBEEF));
        assertEq(base.lpOf(address(this)), 700 ether, "lp burned");
        assertEq(base.supply(), 800 ether, "supply reduced");
        assertFalse(base.locked(), "lock clear");
        console2.log("honest out");
        console2.log(out);
        console2.log("reserve left");
        console2.log(coin.balanceOf(address(meta)));
    }
}

/// Same removal and in-callback exchange as Exploit, but the callback catches
/// the revert so the metapool balance can be read after remove_liquidity returns.
contract CallbackProbe27689 {
    OldBase27689 public base;
    MetaPool27689 public meta;
    Cash27689 public coin;
    uint256 public callbackOut;
    bool public viewLocked;

    constructor() {
        coin = new Cash27689();
        base = new OldBase27689(false);
        meta = new MetaPool27689(base, coin);
    }

    receive() external payable {
        if (msg.sender != address(base)) return;
        (bool ok, bytes memory ret) = address(base).staticcall(abi.encodeWithSignature("get_virtual_price()"));
        viewLocked = !ok && keccak256(ret) == keccak256(abi.encodeWithSignature("Error(string)", "locked"));
        try meta.exchange(100 ether) returns (uint256 out) {
            callbackOut = out;
        } catch {
            callbackOut = 0;
        }
    }

    function attack() external {
        base.init(1000 ether, 1000 ether, address(this));
        coin.mint(address(meta), 1000 ether);
        base.remove_liquidity(900 ether, address(this));
    }
}
