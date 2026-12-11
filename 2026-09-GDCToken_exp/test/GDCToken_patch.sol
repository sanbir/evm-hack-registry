// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;
import "./GDCToken_exp.sol";
contract GDCTokenPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xe3342358e7ccbaebdd1139ad0274c53c5b3ef822.hex";
    function setUp() public { vm.createSelectFork("http://127.0.0.1:8546", FORK_BLOCK); }
    function test_experiment() public {
        vm.etch(GDC, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
        vm.deal(ATTACKER, 1 ether);
        vm.prank(ATTACKER);
        GDCExploit exploit = new GDCExploit();
        uint256 pairBefore = IERC20(WBNB).balanceOf(PAIR);
        uint256 aBefore = IERC20(WBNB).balanceOf(ATTACKER);
        vm.prank(ATTACKER);
        try exploit.attack() { emit log("attack completed"); } catch (bytes memory err) { emit log_named_bytes("attack reverted", err); }
        emit log_named_decimal_int("pair WBNB delta", int256(IERC20(WBNB).balanceOf(PAIR)) - int256(pairBefore), 18);
        emit log_named_decimal_int("attacker WBNB delta", int256(IERC20(WBNB).balanceOf(ATTACKER)) - int256(aBefore), 18);
    }
}
