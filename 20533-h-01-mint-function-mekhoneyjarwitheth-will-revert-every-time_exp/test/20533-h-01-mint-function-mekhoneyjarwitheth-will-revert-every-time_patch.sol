// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched HoneyBox: mekHoneyJarWithETH is payable (Pashov H-01, shipped in
// honeyjar-contracts-v2 51f144f4). Exploit.run is otherwise the vulnerable PoC.
import "../patch/src/test/20533-h-01-mint-function-mekhoneyjarwitheth-will-revert-every-time.sol";

// The control (a paid mint reverts and minted stays 0) is the PoC's own test,
// test_exploit_eth_mint_reverts_and_mints_nothing.
//
// Run offline: forge test --offline -vv
contract Finding20533PatchTest is Test {
    /// Same run, patched box: the 0.1 ETH call mints, so the run's require that
    /// the paid call revert fails and the mint is rolled back with the run.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        HoneyBox box = e.box();

        vm.expectRevert(bytes("value call must revert"));
        e.run{value: 0.1 ether}();

        assertEq(box.minted(), 0, "mint rolled back");
        assertEq(address(box).balance, 0, "price returned");
        assertEq(address(e).balance, 0, "buyer call reverted");

        uint256 id = box.mekHoneyJarWithETH{value: 0.1 ether}(1, 1);
        assertEq(id, 1, "minted id");
        assertEq(box.minted(), 1, "one jar");
        assertEq(address(box).balance, 0.1 ether, "price kept");
        console2.log("patched mint id");
        console2.log(id);
        console2.log("box balance");
        console2.log(address(box).balance);
    }

    /// An honest buyer pays PRICE * amount_. Underpay and overpay still revert
    /// WrongAmount_ETH and leave minted and the balance unchanged.
    function test_patched_paidMintTakesThePrice() public {
        HoneyBox box = new HoneyBox();

        uint256 id = box.mekHoneyJarWithETH{value: 0.1 ether}(1, 1);
        assertEq(id, 1, "first id");
        assertEq(box.minted(), 1, "one jar");
        assertEq(address(box).balance, 0.1 ether, "0.1 ETH");

        uint256 id2 = box.mekHoneyJarWithETH{value: 0.2 ether}(4, 2);
        assertEq(id2, 3, "two more");
        assertEq(box.minted(), 3, "three jars");
        assertEq(address(box).balance, 0.3 ether, "0.3 ETH");

        vm.expectRevert(abi.encodeWithSelector(HoneyBox.WrongAmount_ETH.selector, uint256(0.1 ether), uint256(0)));
        box.mekHoneyJarWithETH(1, 1);

        vm.expectRevert(
            abi.encodeWithSelector(HoneyBox.WrongAmount_ETH.selector, uint256(0.1 ether), uint256(0.2 ether))
        );
        box.mekHoneyJarWithETH{value: 0.2 ether}(1, 1);

        assertEq(box.minted(), 3, "failed payments mint nothing");
        assertEq(address(box).balance, 0.3 ether, "failed payments add nothing");
        console2.log("honest minted");
        console2.log(box.minted());
        console2.log("honest balance");
        console2.log(address(box).balance);
    }
}
