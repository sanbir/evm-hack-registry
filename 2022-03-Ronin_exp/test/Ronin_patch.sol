// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the Ronin bridge (Mar 2022) forged withdrawals.
//
// The fix (patch/fix.diff): MainchainValidator.checkThreshold() keeps the stored
// num/denom ratio and adds a floor in code: the number of validator signatures must
// also reach 8/9 of validatorCount, the threshold Ronin moved to after the hack.
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/MainchainValidator.sol) compiled with the on-chain contract's exact
// compiler settings; it is built by crypto-training's scripts/build-poc-patch.mjs and
// is the same code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2022-03-Ronin_exp --match-path test/Ronin_patch.sol -vv

interface IRoninGateway {
    function withdrawERC20For(
        uint256 _withdrawalId,
        address _user,
        address _token,
        uint256 _amount,
        bytes calldata _signatures
    ) external;
}

interface IMainchainValidator {
    function num() external view returns (uint256);
    function denom() external view returns (uint256);
    function validatorCount() external view returns (uint256);
    function isValidator(address) external view returns (bool);
    function checkThreshold(uint256 _voteCount) external view returns (bool);
}

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
}

contract RoninPatchTest is Test {
    address constant ATTACKER = 0x098B716B8Aaf21512996dC57EB0615e2383E2f96;
    IRoninGateway constant BRIDGE = IRoninGateway(0x1A2a1c938CE3eC39b6D47113c7955bAa9DD454F2);
    IMainchainValidator constant VALIDATOR = IMainchainValidator(0x42B19dca30fd612B1757682C074497847F2B57e0);
    address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;

    uint256 constant WETH_AMOUNT = 173_600 ether;
    uint256 constant USDC_AMOUNT = 25_500_000_000_000; // 25.5M USDC (6 decimals)

    string constant PATCHED_RUNTIME = "patch/runtime/0x42b19dca30fd612b1757682c074497847f2b57e0.hex";

    // The genuine compromised-key signatures from the attack (same bytes as test/Ronin_exp.sol).
    bytes constant SIG_WETH =
        hex"01175db2b62ed80a0973b4ea3581b22629026e3c6767125f14a98dc30194a533744ba284b5855cfbc34c1416e7106bd1d4ce84f13ce816370645aad66c0fcae4771b010984ea09911beeadcd3dab46621bc81071ba91ce24d5b7873bc6a34e34c6aafa563916059051649b3c1930425aa3a79a293cacf24a21bda3b2a46a1e3d39a6551c01f962ee0e333c2f7261b3077bb7b7544001d555df4bc2e6a5cae2b2dac3d1fe3875cd1d12fadbeb4c01f01e196aa36e395a94de074652971c646b4b3b7149b3121b0178bd67c4fa659087c5f7696d912dee9db37802a3393bf4bd799e22eb201e78d90dc3f57e99d8916cd0282face42324f3afa0d96b0a09c4f914f15cac9c11037b1b0102b7a3a587c5be368f324893ed06df7bdcd3817b1880bd6dada86df15bd50d275fc694a8914d1818a2d432f980a97892f303d5a893a3eec176f46957958ecb991c";
    bytes constant SIG_USDC =
        hex"016734b276131c27fa94464db17b44ca517b0a9134b15ee4b776596725741cc7836beea1681dda98a83406515981e1d315d5eba13a0173a5a9688f9f920d7a3f7a1c01155c24a2d7a2ffb02530cf58da40c528301dfc22b21b16267dbf4eba2cd3d087276142bddd1d82404b2e75bd12993606a0c7c7626aa74c4d90bd7e4558fbe4261c01067c5aaba1b8e5bb686cda9efdae909aff86dc83f5be79f13af3ee677fb1791175e0b03401bdf7aa6e604eb995c7670384e6fadef3d687a00fd6d33cd47a0dde1c01dad673b6630394d15f8cca8975351d8272390a6c8bb1cb07cc2b04e8d7ea7a867e56a99e9d0c17a8e0629cebda86ee5a5f8b42610494ad0ed0245ffe9b5287631c012f1fb5b4c2b3718ea69197a5239316fbb9b805be3cdf8420324765ab53144b006b3148921458e629ea254df2c383175ca250e6442b8904a0f50ffdf465f6aa6f1b";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 14_442_834);
        vm.label(address(BRIDGE), "RoninBridge");
        vm.label(address(VALIDATOR), "MainchainValidator");
        vm.label(ATTACKER, "Attacker");
    }

    function _applyPatch() internal {
        vm.etch(address(VALIDATOR), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _forgedWethWithdrawal() internal {
        vm.prank(ATTACKER);
        BRIDGE.withdrawERC20For(2_000_000, ATTACKER, WETH, WETH_AMOUNT, SIG_WETH);
    }

    function _forgedUsdcWithdrawal() internal {
        vm.prank(ATTACKER);
        BRIDGE.withdrawERC20For(2_000_001, ATTACKER, USDC, USDC_AMOUNT, SIG_USDC);
    }

    /// Control: on the original code the two forged withdrawals drain the bridge.
    function test_vulnerable_forgedWithdrawalsDrainBridge() public {
        assertEq(VALIDATOR.num(), 5, "stored quorum numerator");
        assertEq(VALIDATOR.denom(), 9, "stored quorum denominator");
        assertEq(VALIDATOR.validatorCount(), 9, "validator count");
        assertTrue(VALIDATOR.checkThreshold(5), "5 of 9 is a quorum on the original code");

        uint256 ethBefore = ATTACKER.balance;
        uint256 usdcBefore = IERC20Min(USDC).balanceOf(ATTACKER);
        uint256 bridgeWethBefore = IERC20Min(WETH).balanceOf(address(BRIDGE));
        _forgedWethWithdrawal();
        _forgedUsdcWithdrawal();

        emit log_named_decimal_uint("vulnerable: attacker ETH gained", ATTACKER.balance - ethBefore, 18);
        emit log_named_decimal_uint(
            "vulnerable: attacker USDC gained", IERC20Min(USDC).balanceOf(ATTACKER) - usdcBefore, 6
        );
        emit log_named_decimal_uint(
            "vulnerable: bridge WETH lost", bridgeWethBefore - IERC20Min(WETH).balanceOf(address(BRIDGE)), 18
        );
        assertEq(ATTACKER.balance - ethBefore, WETH_AMOUNT, "attacker receives 173,600 ETH");
        assertEq(IERC20Min(USDC).balanceOf(ATTACKER) - usdcBefore, USDC_AMOUNT, "attacker receives 25.5M USDC");
    }

    /// The patched validator: the same two requests with the same 5 signatures revert,
    /// and the bridge keeps its WETH and USDC.
    function test_patched_exploitBlocked() public {
        _applyPatch();

        uint256 ethBefore = ATTACKER.balance;
        uint256 attackerUsdcBefore = IERC20Min(USDC).balanceOf(ATTACKER);
        uint256 bridgeWethBefore = IERC20Min(WETH).balanceOf(address(BRIDGE));
        uint256 bridgeUsdcBefore = IERC20Min(USDC).balanceOf(address(BRIDGE));

        vm.expectRevert(bytes(""));
        _forgedWethWithdrawal();
        vm.expectRevert(bytes(""));
        _forgedUsdcWithdrawal();

        emit log_named_decimal_uint("patched: bridge WETH", IERC20Min(WETH).balanceOf(address(BRIDGE)), 18);
        emit log_named_decimal_uint("patched: bridge USDC", IERC20Min(USDC).balanceOf(address(BRIDGE)), 6);
        assertEq(ATTACKER.balance, ethBefore, "attacker gains no ETH");
        assertEq(IERC20Min(USDC).balanceOf(ATTACKER), attackerUsdcBefore, "attacker gains no USDC");
        assertEq(IERC20Min(WETH).balanceOf(address(BRIDGE)), bridgeWethBefore, "bridge keeps its WETH");
        assertEq(IERC20Min(USDC).balanceOf(address(BRIDGE)), bridgeUsdcBefore, "bridge keeps its USDC");
    }

    /// The floor: with 9 validators, 8 signatures are a quorum and 7 (or 5) are not.
    /// The stored num/denom still apply on top (unchanged storage).
    function test_patched_quorumFloorIsEightOfNine() public {
        _applyPatch();
        assertEq(VALIDATOR.num(), 5, "stored numerator untouched");
        assertEq(VALIDATOR.denom(), 9, "stored denominator untouched");
        assertEq(VALIDATOR.validatorCount(), 9);
        assertFalse(VALIDATOR.checkThreshold(5), "5 of 9 is no longer a quorum");
        assertFalse(VALIDATOR.checkThreshold(7), "7 of 9 is not a quorum");
        assertTrue(VALIDATOR.checkThreshold(8), "8 of 9 is a quorum");
        assertTrue(VALIDATOR.checkThreshold(9), "9 of 9 is a quorum");
    }

    /// Honest flow: after the admin rotates the validator set to 9 new keys (as Ronin did),
    /// a withdrawal signed by 8 of them pays out WETH (as ETH) and USDC; 7 signatures are refused.
    function test_patched_honestWithdrawalWithEightSignatures() public {
        _applyPatch();
        uint256[] memory keys = _rotateValidators();

        address alice = makeAddr("alice");
        uint256 ethAmount = 10 ether;
        uint256 usdcAmount = 1_000_000_000; // 1,000 USDC

        // 7 signatures: below the floor.
        bytes memory sig7 = _sign(_hash(5_000_000, alice, USDC, usdcAmount), keys, 7);
        vm.expectRevert(bytes(""));
        BRIDGE.withdrawERC20For(5_000_000, alice, USDC, usdcAmount, sig7);

        // 8 signatures: accepted.
        bytes memory sig8 = _sign(_hash(5_000_000, alice, USDC, usdcAmount), keys, 8);
        BRIDGE.withdrawERC20For(5_000_000, alice, USDC, usdcAmount, sig8);
        assertEq(IERC20Min(USDC).balanceOf(alice), usdcAmount, "alice receives her USDC");

        bytes memory sigEth = _sign(_hash(5_000_001, alice, WETH, ethAmount), keys, 8);
        BRIDGE.withdrawERC20For(5_000_001, alice, WETH, ethAmount, sigEth);
        assertEq(alice.balance, ethAmount, "alice receives her ETH");

        // The same withdrawal ID cannot be paid twice.
        vm.expectRevert(bytes(""));
        BRIDGE.withdrawERC20For(5_000_000, alice, USDC, usdcAmount, sig8);
    }

    // --- helpers -------------------------------------------------------------

    /// Replace the 9 validators with 9 keys this test controls (Ronin replaced its compromised
    /// validators after the hack). The fork snapshot (anvil_state.json) only holds the storage the
    /// attack touched, so the `validators` array is not there and removeValidator() cannot walk it;
    /// the set is swapped directly in `validatorMap` (slot 0 of MainchainValidator) instead.
    /// validatorCount stays 9; the 5 compromised signers (recovered from the attack's signatures)
    /// are switched off.
    function _rotateValidators() internal returns (uint256[] memory keys) {
        address[5] memory compromised = _recoverAttackSigners();
        for (uint256 i = 0; i < 5; i++) {
            assertTrue(VALIDATOR.isValidator(compromised[i]), "attack signer is a registered validator");
            vm.store(address(VALIDATOR), keccak256(abi.encode(compromised[i], uint256(0))), bytes32(0));
            assertFalse(VALIDATOR.isValidator(compromised[i]), "old validator switched off");
        }
        keys = new uint256[](9);
        for (uint256 i = 0; i < 9; i++) {
            keys[i] = uint256(keccak256(abi.encode("ronin-validator", i)));
            vm.store(address(VALIDATOR), keccak256(abi.encode(vm.addr(keys[i]), uint256(0))), bytes32(uint256(1)));
            assertTrue(VALIDATOR.isValidator(vm.addr(keys[i])), "new validator registered");
        }
        assertEq(VALIDATOR.validatorCount(), 9);
        // verifySignatures requires signers in ascending address order.
        for (uint256 i = 0; i < 9; i++) {
            for (uint256 j = i + 1; j < 9; j++) {
                if (vm.addr(keys[j]) < vm.addr(keys[i])) (keys[i], keys[j]) = (keys[j], keys[i]);
            }
        }
    }

    /// The 5 validator addresses behind the attack's WETH signatures.
    function _recoverAttackSigners() internal pure returns (address[5] memory signers) {
        bytes32 h = keccak256(
            abi.encodePacked("\x19Ethereum Signed Message:\n32", _hash(2_000_000, ATTACKER, WETH, WETH_AMOUNT))
        );
        bytes memory sig = SIG_WETH;
        for (uint256 i = 0; i < 5; i++) {
            bytes32 r;
            bytes32 s;
            uint8 v;
            uint256 off = i * 66;
            assembly {
                r := mload(add(sig, add(off, 33)))
                s := mload(add(sig, add(off, 65)))
                v := and(255, mload(add(sig, add(off, 66))))
            }
            if (v < 27) v += 27;
            signers[i] = ecrecover(h, v, r, s);
        }
    }

    function _hash(uint256 id, address user, address token, uint256 amount) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked("withdrawERC20", id, user, token, amount));
    }

    /// Signature mode 1 (GETH): each entry is 0x01 ‖ r ‖ s ‖ v over the eth-signed-message hash.
    function _sign(bytes32 h, uint256[] memory keys, uint256 n) internal pure returns (bytes memory sigs) {
        bytes32 ethHash = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", h));
        for (uint256 i = 0; i < n; i++) {
            (uint8 v, bytes32 r, bytes32 s) = vm.sign(keys[i], ethHash);
            sigs = abi.encodePacked(sigs, uint8(1), r, s, v);
        }
    }
}
