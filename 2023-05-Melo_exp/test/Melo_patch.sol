// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "./../interface.sol";

// Patch verification for the Melo (MEL / cERC20) unprotected mint, BSC, May 2023.
//
// The fix (patch/fix.diff): mint() requires msg.sender == MINTER before _mint.
// MINTER is the address the constructor preminted 62,000,000 MEL to. The patched
// runtime in patch/runtime/<address>.hex is the patched source (patch/src/cERC20.sol)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2023-05-Melo_exp -vv

interface IMEL is IERC20 {
    function mint(address account, uint256 amount, string memory txId) external returns (bool);
}

contract MeloPatchTest is Test {
    IMEL MEL = IMEL(0x9A1aEF8C9ADA4224aD774aFdaC07C24955C92a54);
    IERC20 USDT = IERC20(0x55d398326f99059fF775485246999027B3197955);
    Uni_Router_V2 Router = Uni_Router_V2(0x10ED43C718714eb63d5aA57B78B54704E256024E);
    Uni_Pair_V2 Pair = Uni_Pair_V2(0x6a8C4448763C08aDEb80ADEbF7A29b9477Fa0628);

    // Constructor argument `account` (verified ConstructorArguments). The only mint
    // that had happened by the fork block was the constructor premint to this address.
    address constant MINTER = 0x09ceac97AE16D86126edc0CDF12acb81efD7E15d;
    uint256 constant SUPPLY = 62_000_000 ether;
    // USDT the vulnerable swap pays the attacker (no pre-balance). From the PoC trace.
    uint256 constant SWAP_OUT = 90_488_670_389_646_322_334_139;

    string constant PATCHED_RUNTIME = "patch/runtime/0x9a1aef8c9ada4224ad774afdac07c24955c92a54.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 27_960_445);
        vm.label(address(MEL), "MEL");
        vm.label(address(USDT), "USDT");
        vm.label(address(Pair), "MEL/USDT Pair");
        vm.label(address(Router), "PancakeRouter");
        vm.label(MINTER, "Premint recipient");
    }

    function _applyPatch() internal {
        vm.etch(address(MEL), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The DeFiHackLabs attack from test/Melo_exp.sol, same calls, same caller.
    function attack() external {
        uint256 mintAmount = MEL.balanceOf(address(Pair)) * 50;
        MEL.mint(address(this), mintAmount, "");
        MEL.approve(address(Router), mintAmount);
        address[] memory path = new address[](2);
        path[0] = address(MEL);
        path[1] = address(USDT);
        Router.swapExactTokensForTokensSupportingFeeOnTransferTokens(
            mintAmount, 0, path, address(this), block.timestamp
        );
    }

    /// Control: the unpatched mint prints 50× the pair's MEL and the swap takes the USDT.
    function test_vulnerable_mintDrainsPair() public {
        uint256 supplyBefore = MEL.totalSupply();
        uint256 pairUsdtBefore = USDT.balanceOf(address(Pair));
        uint256 pairMelBefore = MEL.balanceOf(address(Pair));
        uint256 attackerBefore = USDT.balanceOf(address(this));
        assertEq(supplyBefore, SUPPLY, "supply is the constructor premint");
        // Foundry deploys this test at an address that already holds 0.01 USDT in the
        // fork state (the same dust the original trace's final balance includes).
        assertEq(attackerBefore, 0.01 ether, "pre-existing USDT on the test address");

        this.attack();

        emit log_named_decimal_uint("vulnerable: attacker USDT", USDT.balanceOf(address(this)), 18);
        emit log_named_decimal_uint("vulnerable: pair USDT left", USDT.balanceOf(address(Pair)), 18);
        emit log_named_decimal_uint("vulnerable: supply", MEL.totalSupply(), 18);
        assertEq(USDT.balanceOf(address(this)), attackerBefore + SWAP_OUT, "attacker received the swap output");
        assertEq(MEL.balanceOf(address(this)), 0, "minted MEL was sold");
        assertGt(MEL.totalSupply(), supplyBefore, "mint inflated the supply");
        assertEq(MEL.totalSupply(), supplyBefore + pairMelBefore * 50, "minted 50x the pair MEL");
        assertLt(USDT.balanceOf(address(Pair)), pairUsdtBefore, "pair paid the swap");
        assertEq(pairUsdtBefore - USDT.balanceOf(address(Pair)), SWAP_OUT, "pair lost exactly the swap output");
    }

    /// The patched contract: the same attack reverts and the pair's USDT stays put.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 supplyBefore = MEL.totalSupply();
        uint256 pairUsdtBefore = USDT.balanceOf(address(Pair));
        uint256 pairMelBefore = MEL.balanceOf(address(Pair));
        uint256 attackerBefore = USDT.balanceOf(address(this));
        assertEq(supplyBefore, SUPPLY, "supply is the constructor premint");
        assertEq(attackerBefore, 0.01 ether, "pre-existing USDT on the test address");

        vm.expectRevert(bytes("not minter"));
        this.attack();

        emit log_named_decimal_uint("patched: attacker USDT", USDT.balanceOf(address(this)), 18);
        emit log_named_decimal_uint("patched: pair USDT", USDT.balanceOf(address(Pair)), 18);
        emit log_named_decimal_uint("patched: pair MEL", MEL.balanceOf(address(Pair)), 18);
        emit log_named_decimal_uint("patched: supply", MEL.totalSupply(), 18);
        assertEq(USDT.balanceOf(address(this)), attackerBefore, "attacker gained no USDT");
        assertEq(MEL.balanceOf(address(this)), 0, "attacker received no MEL");
        assertEq(MEL.totalSupply(), supplyBefore, "supply unchanged");
        assertEq(USDT.balanceOf(address(Pair)), pairUsdtBefore, "pair USDT untouched");
        assertEq(MEL.balanceOf(address(Pair)), pairMelBefore, "pair MEL untouched");
    }

    /// The premint recipient can still mint, and holders can still transfer. A stranger cannot mint.
    function test_patched_minterCanMintAndHoldersCanTransfer() public {
        _applyPatch();
        uint256 supplyBefore = MEL.totalSupply();
        uint256 pairUsdtBefore = USDT.balanceOf(address(Pair));
        uint256 pairMelBefore = MEL.balanceOf(address(Pair));

        address stranger = makeAddr("stranger");
        vm.prank(stranger);
        vm.expectRevert(bytes("not minter"));
        MEL.mint(stranger, 1 ether, "nope");
        assertEq(MEL.totalSupply(), supplyBefore, "stranger did not mint");
        assertEq(MEL.balanceOf(stranger), 0);

        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        uint256 amount = 1_000 ether;
        vm.prank(MINTER);
        assertTrue(MEL.mint(alice, amount, "deposit-1"), "authorized mint returns true");
        assertEq(MEL.balanceOf(alice), amount, "alice received the mint");
        assertEq(MEL.totalSupply(), supplyBefore + amount, "supply grew by the authorized mint only");

        vm.prank(alice);
        assertTrue(MEL.transfer(bob, 400 ether));
        assertEq(MEL.balanceOf(bob), 400 ether, "bob received the transfer");
        assertEq(MEL.balanceOf(alice), 600 ether, "alice kept the remainder");
        assertEq(MEL.totalSupply(), supplyBefore + amount, "transfer did not change supply");
        assertEq(USDT.balanceOf(address(Pair)), pairUsdtBefore, "pool USDT unchanged");
        assertEq(MEL.balanceOf(address(Pair)), pairMelBefore, "pool MEL unchanged");

        emit log_named_decimal_uint("patched: alice MEL", MEL.balanceOf(alice), 18);
        emit log_named_decimal_uint("patched: bob MEL", MEL.balanceOf(bob), 18);
        emit log_named_decimal_uint("patched: supply after honest mint", MEL.totalSupply(), 18);
    }
}
