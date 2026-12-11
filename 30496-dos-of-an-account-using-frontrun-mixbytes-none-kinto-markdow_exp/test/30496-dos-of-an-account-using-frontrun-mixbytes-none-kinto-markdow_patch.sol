// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Factory.deployContract()
// rejects init code of a Wallet bound to this factory, the check Kinto shipped in
// kinto-core commit 296b98d. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/30496-dos-of-an-account-using-frontrun-mixbytes-none-kinto-markdow.sol";

// Patch verification for finding 30496 (Kinto deployContract front-runs createAccount).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/30496-dos-of-an-account-using-frontrun-mixbytes-none-kinto-markdow_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding30496PatchTest is Test {
    /// Same attack, patched factory: the front-running deployContract reverts, the
    /// wallet address stays empty, and the owner can still create, fund and drain
    /// a registered wallet at the same salt.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Factory factory = e.factory();
        Asset token = e.token();
        address owner = address(e.owner());
        address predicted = factory.getAddress(owner, e.SALT());

        vm.expectRevert(bytes("Direct KintoWallet deployment not allowed"));
        e.run();

        // The front-run did not occupy the owner's wallet address.
        assertEq(predicted.code.length, 0, "no wallet squatted");
        assertEq(e.walletAddr(), address(0), "run rolled back");
        assertEq(token.balanceOf(predicted), 0, "no tokens stuck");

        // The owner's own createAccount now registers the wallet and the withdraw pays.
        e.runControl();
        assertTrue(factory.getWalletTimestamp(predicted) != 0, "walletTs set");
        assertTrue(e.controlWithdrew(), "withdraw ok");
        assertEq(token.balanceOf(owner), 1_000 ether, "owner paid 1000");
        assertEq(token.balanceOf(predicted), 0, "wallet emptied");
        console2.log("walletTs after createAccount", factory.getWalletTimestamp(predicted));
        console2.log("owner balance", token.balanceOf(owner));
    }

    /// createAccount still deploys and registers wallets, and a registered wallet
    /// still pays its owner.
    function test_patched_createAccountThenWithdraw() public {
        Exploit e = new Exploit();
        e.runControl();
        assertTrue(e.controlWithdrew(), "withdraw ok");
        assertEq(e.controlBalance(), 1_000 ether, "owner paid 1000");
    }

    /// deployContract still deploys arbitrary non-wallet contracts for KYC'd callers.
    function test_patched_deployContractStillDeploysOtherContracts() public {
        Asset token = new Asset();
        Factory factory = new Factory(token);
        bytes memory code = type(Asset).creationCode;
        address predicted = address(
            uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), address(factory), bytes32(uint256(7)), keccak256(code)))))
        );
        address deployed = factory.deployContract(0, code, bytes32(uint256(7)));
        assertEq(deployed, predicted, "CREATE2 address");
        assertGt(deployed.code.length, 0, "deployed");
        assertEq(factory.getWalletTimestamp(deployed), 0, "not a wallet");
        Asset(deployed).mint(address(this), 5);
        assertEq(Asset(deployed).balanceOf(address(this)), 5, "works");
    }

    /// A Wallet bound to a different factory is not this factory's wallet; it may
    /// still be deployed (its address can never collide with getAddress here).
    function test_patched_foreignWalletStillDeployable() public {
        Asset token = new Asset();
        Factory factory = new Factory(token);
        bytes memory code =
            abi.encodePacked(type(Wallet).creationCode, abi.encode(address(this), token, address(0xBEEF)));
        address deployed = factory.deployContract(0, code, bytes32(uint256(7)));
        assertEq(address(Wallet(deployed).factory()), address(0xBEEF), "foreign factory");
        assertTrue(deployed != factory.getAddress(address(this), 7), "different address");
    }
}
