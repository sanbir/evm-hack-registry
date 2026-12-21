// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// Patched copy of the PoC contracts (patch/fix.diff): Burve.uniswapV3MintCallback
// reverts with UniswapV3MintCallbackSenderNotPool unless msg.sender is the pool,
// the check shipped in itos-finance/Burve commit a2a6cc1. BurveFixed is unchanged.
import {
    Exploit,
    Token,
    Pool,
    Burve
} from "../patch/src/test/55211-c-04-draining-approved-tokens-by-unrestricted-uniswapv3mintc.sol";

// Patch verification for finding 55211.
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/55211-c-04-draining-approved-tokens-by-unrestricted-uniswapv3mintc_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract BurveMintCallbackPatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    /// Same attack, patched Burve: run() reverts in the callback, and a funded
    /// victim keeps both balances when pull() is called by the exploit.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(
            abi.encodeWithSelector(Burve.UniswapV3MintCallbackSenderNotPool.selector, address(e))
        );
        e.run();

        // run() rolls the mint back with the revert. Repeat the same calls through
        // pull() so the balances after the reverting callback can be read.
        e.fundVictim();
        e.approveBurve();
        assertEq(e.token0().balanceOf(address(e.victim())), 1000 ether, "funded token0");
        assertEq(e.token1().balanceOf(address(e.victim())), 250 ether, "funded token1");

        vm.expectRevert(
            abi.encodeWithSelector(Burve.UniswapV3MintCallbackSenderNotPool.selector, address(e))
        );
        e.pull();

        assertEq(e.token0().balanceOf(address(e.victim())), 1000 ether, "victim keeps token0");
        assertEq(e.token1().balanceOf(address(e.victim())), 250 ether, "victim keeps token1");
        assertEq(e.token0().balanceOf(ATTACKER), 0, "attacker token0");
        assertEq(e.token1().balanceOf(ATTACKER), 0, "attacker token1");
        assertEq(e.token0().balanceOf(address(e.pool())), 0, "pool token0");
        assertEq(e.token1().balanceOf(address(e.pool())), 0, "pool token1");

        e.take();
        assertEq(e.token0().balanceOf(ATTACKER), 0, "skim token0");
        assertEq(e.token1().balanceOf(ATTACKER), 0, "skim token1");
        assertEq(e.token0().balanceOf(address(e.victim())), 1000 ether, "victim token0 after skim");
        assertEq(e.token1().balanceOf(address(e.victim())), 250 ether, "victim token1 after skim");

        emit log_named_uint("patched victim token0", e.token0().balanceOf(address(e.victim())));
        emit log_named_uint("patched victim token1", e.token1().balanceOf(address(e.victim())));
        emit log_named_uint("patched attacker token0", e.token0().balanceOf(ATTACKER));
        emit log_named_uint("patched attacker token1", e.token1().balanceOf(ATTACKER));
    }

    /// The pool can still collect the amounts it names from an approved account.
    function test_patched_poolCallbackPaysTheOwedAmounts() public {
        Token token0 = new Token("Token0", "TK0");
        Token token1 = new Token("Token1", "TK1");
        Pool pool = new Pool(token0, token1);
        Burve burve = new Burve(address(token0), address(token1), pool);

        token0.mint(address(this), 1000 ether);
        token1.mint(address(this), 250 ether);
        token0.approve(address(burve), type(uint256).max);
        token1.approve(address(burve), type(uint256).max);

        vm.prank(address(pool));
        burve.uniswapV3MintCallback(400 ether, 100 ether, abi.encode(address(this)));

        assertEq(token0.balanceOf(address(pool)), 400 ether, "pool token0");
        assertEq(token1.balanceOf(address(pool)), 100 ether, "pool token1");
        assertEq(token0.balanceOf(address(this)), 600 ether, "payer token0 left");
        assertEq(token1.balanceOf(address(this)), 150 ether, "payer token1 left");

        emit log_named_uint("pool collected token0", token0.balanceOf(address(pool)));
        emit log_named_uint("pool collected token1", token1.balanceOf(address(pool)));
        emit log_named_uint("payer token0 left", token0.balanceOf(address(this)));
        emit log_named_uint("payer token1 left", token1.balanceOf(address(this)));
    }
}
