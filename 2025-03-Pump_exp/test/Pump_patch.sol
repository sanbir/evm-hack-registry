// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import "forge-std/Test.sol";
import "./Pump_exp.sol"; // AttackContract (the DeFiHackLabs exploit) and the BSC address constants

// Patch verification for the Pump / TiPTAG launchpad tokens (BSC, March 2025).
//
// The fix (patch/fix.diff): Token._beforeTokenTransfer() no longer lets every transfer
// *from* the token contract reach the not-yet-listed pair. Before listing, only the DEX
// router pulling the contract's own tokens (the addLiquidityETH in _makeLiquidityPool())
// may move tokens into the pair, so buyToken(..., receiver = pair) reverts with
// TokenNotListed(). The patched runtime in patch/runtime/<address>.hex is the patched
// source (patch/src/contracts/Token.sol) compiled with the on-chain contract's exact
// compiler settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is
// the same code the EVM Playground runs in "Patched" mode. All four victim tokens run the
// same bytecode, so the same patch is etched over each of them.
//
// Run: _shared/run_poc.sh 2025-03-Pump_exp --match-path test/Pump_patch.sol -vv

interface IPumpToken {
    function buyToken(uint256 expectAmount, address sellsman, uint16 slippage, address receiver)
        external
        payable
        returns (uint256);
    function listed() external view returns (bool);
    function pair() external view returns (address);
    function bondingCurveSupply() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
}

contract PumpPatchTest is Test {
    bytes4 constant TOKEN_NOT_LISTED = bytes4(keccak256("TokenNotListed()"));
    uint256 constant LIQUIDITY_AMOUNT = 200_000_000 ether;
    uint256 constant BONDING_CURVE_TOTAL = 650_000_000 ether;

    address[4] tokens = [TAGAIFUN_TOKEN, GROK_TOKEN, PEPE_TOKEN, TEST_TOKEN];

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 47_169_116 - 1);
        vm.label(TAGAIFUN_TOKEN, "TAGAIFUN");
        vm.label(GROK_TOKEN, "GROK");
        vm.label(PEPE_TOKEN, "PEPE");
        vm.label(TEST_TOKEN, "TEST");
    }

    receive() external payable {}

    function _applyPatch() internal {
        for (uint256 i = 0; i < tokens.length; i++) {
            string memory path =
                string.concat("patch/runtime/", vm.toLowercase(vm.toString(tokens[i])), ".hex");
            vm.etch(tokens[i], vm.parseBytes(vm.trim(vm.readFile(path))));
        }
    }

    /// The fork state already has code at this test contract's first CREATE address (the
    /// Playground's recorded exploit), so the exploit is deployed with CREATE2 instead.
    /// Its constructor still records this test contract as `attacker`.
    function _deployAttack() internal returns (AttackContract) {
        return new AttackContract{salt: bytes32(uint256(0x50a7))}();
    }

    function _attackArgs() internal view returns (address[] memory list) {
        list = new address[](4);
        for (uint256 i = 0; i < 4; i++) list[i] = tokens[i];
    }

    /// Control: on the original code the attack nets ~11.29 BNB for its deployer.
    function test_vulnerable_exploitProfits() public {
        uint256 before = address(this).balance;
        AttackContract attack = _deployAttack();
        attack.start(_attackArgs());
        uint256 profit = address(this).balance - before;
        emit log_named_decimal_uint("vulnerable: attacker profit (BNB)", profit, 18);
        for (uint256 i = 0; i < 4; i++) {
            assertTrue(IPumpToken(tokens[i]).listed(), "vulnerable: token force-listed");
        }
        assertGt(profit, 11 ether, "vulnerable: the attack should net ~11.29 BNB");
    }

    /// Patched: the same attack reverts at the first buy with receiver = pair; no pair is
    /// seeded, no token is listed, and the attacker gets nothing.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256[4] memory supplyBefore;
        uint256[4] memory pairWbnbBefore;
        for (uint256 i = 0; i < 4; i++) {
            IPumpToken t = IPumpToken(tokens[i]);
            supplyBefore[i] = t.bondingCurveSupply();
            pairWbnbBefore[i] = IERC20(WBNB_ADDR).balanceOf(t.pair());
            assertEq(t.balanceOf(t.pair()), 0, "pair starts empty");
        }
        uint256 before = address(this).balance;

        AttackContract attack = _deployAttack();
        vm.expectRevert(TOKEN_NOT_LISTED);
        attack.start(_attackArgs());

        assertEq(address(this).balance, before, "attacker gains nothing");
        for (uint256 i = 0; i < 4; i++) {
            IPumpToken t = IPumpToken(tokens[i]);
            assertFalse(t.listed(), "token not force-listed");
            assertEq(t.balanceOf(t.pair()), 0, "pair still holds no tokens");
            assertEq(IERC20(WBNB_ADDR).balanceOf(t.pair()), pairWbnbBefore[i], "pair WBNB unchanged");
            assertEq(t.bondingCurveSupply(), supplyBefore[i], "curve untouched");
        }
        emit log_named_decimal_uint("patched: attacker profit (BNB)", address(this).balance - before, 18);
    }

    /// Patched: the launchpad still works. A buyer gets curve tokens, cannot push them into
    /// the pair before listing, and the buy that completes the curve lists the token with
    /// the full 200M liquidityAmount in the pair.
    function test_patched_buyAndListingStillWork() public {
        _applyPatch();
        IPumpToken t = IPumpToken(TEST_TOKEN);
        address pair = t.pair();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        vm.deal(alice, 1 ether);
        vm.deal(bob, 30 ether);

        // an ordinary bonding-curve buy
        uint256 supplyBefore = t.bondingCurveSupply();
        vm.prank(alice, alice);
        uint256 got = t.buyToken{value: 0.1 ether}(0, address(0), 0, alice);
        assertGt(got, 0, "alice bought tokens");
        assertEq(t.balanceOf(alice), got, "alice holds them");
        assertEq(t.bondingCurveSupply(), supplyBefore + got, "curve supply grows");

        // before listing a holder still cannot transfer into the pair
        vm.prank(alice);
        vm.expectRevert(TOKEN_NOT_LISTED);
        t.transfer(pair, got);

        // completing the curve lists the token: the router's pull of liquidityAmount passes the guard
        vm.prank(bob, bob);
        uint256 bobGot = t.buyToken{value: 30 ether}(0, address(0), 0, bob);
        assertEq(t.bondingCurveSupply(), BONDING_CURVE_TOTAL, "curve completed");
        assertEq(t.balanceOf(bob), bobGot, "bob holds the rest of the curve");
        assertTrue(t.listed(), "token listed");
        assertEq(t.balanceOf(pair), LIQUIDITY_AMOUNT, "pair holds the full 200M listing tokens");
        uint256 pairWbnb = IERC20(WBNB_ADDR).balanceOf(pair);
        assertGt(pairWbnb, 15 ether, "pair holds the curve's BNB");
        emit log_named_decimal_uint("patched: listing tokens in pair", t.balanceOf(pair), 18);
        emit log_named_decimal_uint("patched: listing WBNB in pair", pairWbnb, 18);

        // after listing, transfers into the pair work again
        vm.prank(alice);
        t.transfer(pair, got);
        assertEq(t.balanceOf(pair), LIQUIDITY_AMOUNT + got, "listed token transfers freely");
    }
}
