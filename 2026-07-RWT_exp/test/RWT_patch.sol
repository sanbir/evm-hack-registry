// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the RWT (Jul 2026) burn-from-pair exploit.
//
// The fix (patch/fix.diff): RWT.burn(_From, _amount) now spends _From's allowance to
// the caller whenever the caller burns tokens it does not own (ERC20Burnable.burnFrom
// semantics). A role holder can still burn its own balance, or tokens a holder approved,
// but it can no longer delete the AMM pair's reserve, which never approves anyone.
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-07-RWT_exp --match-path test/RWT_patch.sol -vv

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

interface IRWT is IERC20Like {
    function burn(address _From, uint256 _amount) external;
    function hasRole(address) external view returns (bool);
}

interface IPair {
    function getReserves() external view returns (uint112, uint112, uint32);
    function token0() external view returns (address);
}

contract RWTPatchTest is Test {
    address constant ATTACKER = 0x84DD3A5D4DE44c8ad0CE032BeAb8bc3f01D1dcf7;
    address constant ATTACK_CONTRACT = 0x7ed953Ff42509568f620aa340a33A9373447f4CE;
    address constant SELL_CONTRACT = 0x8812bB5fB89D69D35Ac84D2C37B55769395b9f90;
    address constant RWT_USDT_PAIR = 0xC1c2ef25372f12CE18d35044446064B720C4aA27;
    address constant USDT = 0x55d398326f99059fF775485246999027B3197955;
    IRWT constant RWT = IRWT(0xf8A36777415C09fEAfF3dC78DcBb3ed00ce989Cd);

    uint256 constant FORK_BLOCK = 110_827_952;
    string constant PATCHED_RUNTIME = "patch/runtime/0xf8a36777415c09feaff3dc78dcbb3ed00ce989cd.hex";

    // Same calldata as test/RWT_exp.sol (the real attack tx).
    bytes constant EXPLOIT_CALLDATA =
        hex"695581b2000000000000000000000000f8a36777415c09feaff3dc78dcbb3ed00ce989cd000000000000000000000000c1c2ef25372f12ce18d35044446064b720c4aa270000000000000000000000008812bb5fb89d69d35ac84d2c37b55769395b9f90000000000000000000000000418a87640beebaca8f013d237ee5595a521a6d3b";

    // OpenZeppelin v5 IERC20Errors.ERC20InsufficientAllowance(address spender, uint256 allowance, uint256 needed)
    bytes4 constant INSUFFICIENT_ALLOWANCE = bytes4(keccak256("ERC20InsufficientAllowance(address,uint256,uint256)"));

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", FORK_BLOCK - 1);
        vm.label(ATTACKER, "Attacker");
        vm.label(ATTACK_CONTRACT, "AttackContract");
        vm.label(SELL_CONTRACT, "SellContract");
        vm.label(RWT_USDT_PAIR, "RWT/USDT Pair");
        vm.label(USDT, "USDT");
        vm.label(address(RWT), "RWT");
    }

    function _applyPatch() internal {
        vm.etch(address(RWT), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _pairUsdt() internal view returns (uint256) {
        return IERC20Like(USDT).balanceOf(RWT_USDT_PAIR);
    }

    function _pairRwt() internal view returns (uint256) {
        return RWT.balanceOf(RWT_USDT_PAIR);
    }

    function _attack() internal returns (bool ok, bytes memory ret) {
        vm.prank(ATTACKER, ATTACKER);
        (ok, ret) = ATTACK_CONTRACT.call(EXPLOIT_CALLDATA);
    }

    /// Control: on the original RWT the same attack drains the pair.
    function test_vulnerable_exploitDrainsPair() public {
        uint256 usdtBefore = IERC20Like(USDT).balanceOf(ATTACKER);
        uint256 pairUsdtBefore = _pairUsdt();
        uint256 pairRwtBefore = _pairRwt();

        (bool ok,) = _attack();
        assertTrue(ok, "exploit should succeed on the original code");

        uint256 gain = IERC20Like(USDT).balanceOf(ATTACKER) - usdtBefore;
        emit log_named_decimal_uint("vulnerable: attacker USDT profit", gain, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT before", pairUsdtBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT after", _pairUsdt(), 18);
        emit log_named_decimal_uint("vulnerable: pair RWT before", pairRwtBefore, 18);
        emit log_named_uint("vulnerable: pair RWT after (wei)", _pairRwt());
        assertGt(gain, 100_000 ether, "attacker profits on the original code");
        assertLt(_pairUsdt(), 1_000 ether, "pair USDT drained");
    }

    /// The patched token: the same attack reverts at the first burn(pair, ...) and nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 usdtBefore = IERC20Like(USDT).balanceOf(ATTACKER);
        uint256 pairUsdtBefore = _pairUsdt();
        uint256 pairRwtBefore = _pairRwt();
        uint256 supplyBefore = RWT.totalSupply();

        (bool ok, bytes memory ret) = _attack();
        assertFalse(ok, "attack must revert on the patched token");
        // The first sell() reverts inside RWT.burn(pair, ...) with ERC20InsufficientAllowance.
        // AttackContract ignores the failed sell(), but it has already paid USDT into the pair,
        // so repaying the 1,000,000 USDT flash loan fails and the whole transaction reverts.
        assertEq(ret, abi.encodeWithSignature("Error(string)", "transferFrom reverted"), "flash-loan repayment fails");

        emit log_named_decimal_uint("patched: attacker USDT profit", IERC20Like(USDT).balanceOf(ATTACKER) - usdtBefore, 18);
        emit log_named_decimal_uint("patched: pair USDT after", _pairUsdt(), 18);
        emit log_named_decimal_uint("patched: pair RWT after", _pairRwt(), 18);
        assertEq(IERC20Like(USDT).balanceOf(ATTACKER), usdtBefore, "attacker gains nothing");
        assertEq(_pairUsdt(), pairUsdtBefore, "pair keeps its USDT");
        assertEq(_pairRwt(), pairRwtBefore, "pair keeps its RWT");
        assertEq(RWT.totalSupply(), supplyBefore, "nothing burned");
    }

    /// burn() still works for its legitimate uses: a role holder burning its own tokens,
    /// or tokens a holder approved; burning an unapproved balance (the pair's) reverts.
    function test_patched_burnOwnOrApprovedStillWorks() public {
        _applyPatch();
        assertTrue(RWT.hasRole(SELL_CONTRACT), "sell contract holds the role");

        // 1. A role holder burns its own balance: no allowance needed.
        address holder = makeAddr("holder");
        deal(address(RWT), SELL_CONTRACT, 1_000 ether);
        uint256 supply0 = RWT.totalSupply();
        vm.prank(SELL_CONTRACT);
        RWT.burn(SELL_CONTRACT, 400 ether);
        assertEq(RWT.balanceOf(SELL_CONTRACT), 600 ether, "own burn reduces own balance");
        assertEq(RWT.totalSupply(), supply0 - 400 ether, "own burn reduces supply");

        // 2. Burning the pair's reserve without its approval reverts; reserves untouched.
        uint256 pairRwt = _pairRwt();
        vm.prank(SELL_CONTRACT);
        vm.expectRevert(abi.encodeWithSelector(INSUFFICIENT_ALLOWANCE, SELL_CONTRACT, 0, 1_000 ether));
        RWT.burn(RWT_USDT_PAIR, 1_000 ether);
        assertEq(_pairRwt(), pairRwt, "pair RWT untouched");

        // 3. A holder that approved the role holder can have that amount burned, and the allowance is spent.
        deal(address(RWT), holder, 500 ether);
        vm.prank(holder);
        RWT.approve(SELL_CONTRACT, 300 ether);
        vm.prank(SELL_CONTRACT);
        RWT.burn(holder, 300 ether);
        assertEq(RWT.balanceOf(holder), 200 ether, "approved burn reduces holder balance");
        assertEq(RWT.allowance(holder, SELL_CONTRACT), 0, "allowance spent");

        // 4. ...but not more than approved.
        vm.prank(SELL_CONTRACT);
        vm.expectRevert(abi.encodeWithSelector(INSUFFICIENT_ALLOWANCE, SELL_CONTRACT, 0, 1));
        RWT.burn(holder, 1);

        // 5. Callers without the role are still rejected.
        vm.prank(holder);
        vm.expectRevert("Ownable: caller is not the owner");
        RWT.burn(holder, 1);
    }
}
