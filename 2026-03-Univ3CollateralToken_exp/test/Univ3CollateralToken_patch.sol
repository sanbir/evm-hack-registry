// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "./Univ3CollateralToken_exp.sol";

// Patch verification for the Univ3CollateralToken (Interest Protocol, Optimism, Mar 2026)
// per-minter collateral accounting bug.
//
// The fix (patch/fix.diff): the list of deposited Uniswap V3 positions is keyed by the
// vault's address instead of by vault.minter(). deposit() credits the position to the vault
// it is deposited into, balanceOf(vault) values only that vault's positions, and transfer()
// (the vault's withdraw / liquidation path) reads the same per-vault list. The storage
// layout is unchanged (the same mapping(address => uint256[]), a different key).
//
// The patched runtime in patch/runtime/<address>.hex is the patched source compiled with
// the on-chain implementation's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched"
// mode. The proxy 0x7131…195c delegatecalls into that implementation address.
//
// Run offline: _shared/run_poc.sh 2026-03-Univ3CollateralToken_exp --match-path test/Univ3CollateralToken_patch.sol -vv

interface IUniv3CollateralTokenView {
    function balanceOf(address vault) external view returns (uint256);
    function _nftVaultController() external view returns (address);
}

interface INftVaultControllerLike {
    function mintVault(uint96 id) external returns (address);
    function NftVaultAddress(uint96 id) external view returns (address);
}

interface IVaultControllerLike {
    function mintVault() external returns (address);
    function vaultAddress(uint96 id) external view returns (address);
    function vaultLiability(uint96 id) external view returns (uint192);
}

interface IVaultLike {
    function withdrawErc20(address token, uint256 amount) external;
    function baseLiability() external view returns (uint256);
}

contract Univ3CollateralTokenPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x833a17fa29bc2772e4302823b7d39edd7c4bb79a.hex";

    IInterestVaultController constant CONTROLLER = IInterestVaultController(VAULT_CONTROLLER);
    IUniv3CollateralTokenView constant WRAPPER = IUniv3CollateralTokenView(UNIV3_COLLATERAL_TOKEN);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8550", 149_373_832);
        vm.label(VULNERABLE_IMPLEMENTATION, "Univ3CollateralToken Implementation");
        vm.label(UNIV3_COLLATERAL_TOKEN, "Univ3CollateralToken Proxy");
        vm.label(VAULT_CONTROLLER, "VaultController Proxy");
        // The PoC's attack contract, etched onto the historical address that owns vaults 40..69.
        InterestAttack helper = new InterestAttack();
        vm.etch(ATTACK_CONTRACT, address(helper).code);
    }

    function _applyPatch() internal {
        vm.etch(VULNERABLE_IMPLEMENTATION, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    struct Run {
        uint256 oneVaultUsdcCapacity;
        uint256 usdcGain;
        uint256 usdceGain;
        uint256 primaryReserveLost;
        uint256 secondaryReserveLost;
    }

    /// The PoC's attack, unchanged: 3 WETH seed, one Uni V3 NFT deposited against vault 40,
    /// then USDC borrows on 3 vaults and USDI borrows on 2 more, USDI redeemed for USDC.e.
    function _attack() internal returns (Run memory r) {
        uint256 primaryBefore = IERC20(OP_USDC).balanceOf(USDI);
        uint256 secondaryBefore = IERC20(OP_USDC_E).balanceOf(USDI);
        uint256 usdcBefore = IERC20(OP_USDC).balanceOf(ATTACKER);
        uint256 usdceBefore = IERC20(OP_USDC_E).balanceOf(ATTACKER);
        deal(OP_WETH, ATTACK_CONTRACT, 3 ether);
        r.oneVaultUsdcCapacity = InterestAttack(ATTACK_CONTRACT).run(ATTACKER, 3 ether);
        r.usdcGain = IERC20(OP_USDC).balanceOf(ATTACKER) - usdcBefore;
        r.usdceGain = IERC20(OP_USDC_E).balanceOf(ATTACKER) - usdceBefore;
        r.primaryReserveLost = primaryBefore - IERC20(OP_USDC).balanceOf(USDI);
        r.secondaryReserveLost = secondaryBefore - IERC20(OP_USDC_E).balanceOf(USDI);
    }

    function _log(string memory tag, Run memory r) internal {
        emit log_named_string("run", tag);
        emit log_named_decimal_uint("  one-vault USDC capacity", r.oneVaultUsdcCapacity, 6);
        emit log_named_decimal_uint("  attacker USDC gain", r.usdcGain, 6);
        emit log_named_decimal_uint("  attacker USDC.e gain", r.usdceGain, 6);
        emit log_named_decimal_uint("  USDI primary reserve lost (USDC)", r.primaryReserveLost, 6);
        emit log_named_decimal_uint("  USDI secondary reserve lost (USDC.e)", r.secondaryReserveLost, 6);
    }

    /// Control: on the original code one NFT backs every vault of the minter.
    function test_vulnerable_oneNftBacksEveryVault() public {
        Run memory r = _attack();
        _log("vulnerable", r);
        uint96[] memory ids = CONTROLLER.vaultIDs(ATTACK_CONTRACT);
        emit log_named_decimal_uint("  borrowing power of vault 41 (holds no NFT)", CONTROLLER.vaultBorrowingPower(ids[1]), 18);
        assertGt(r.usdcGain, r.oneVaultUsdcCapacity * 2, "USDC borrowed on several vaults against one NFT");
        assertGt(r.usdcGain + r.usdceGain, r.oneVaultUsdcCapacity * 4, "USDC + USDC.e > 4x one vault");
        assertGt(CONTROLLER.vaultBorrowingPower(ids[1]), 0, "a vault that holds nothing still has borrowing power");
    }

    /// Patched: the same attack only gets the single loan the deposited NFT really backs.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        Run memory r = _attack();
        _log("patched", r);

        uint96[] memory ids = CONTROLLER.vaultIDs(ATTACK_CONTRACT);
        assertEq(ids[0], 40, "vault 40 is the one the NFT was deposited into");
        // Only vault 40 borrowed, and only up to its own capacity.
        assertLe(r.usdcGain, r.oneVaultUsdcCapacity, "no more USDC than one vault's capacity");
        assertEq(r.primaryReserveLost, r.usdcGain, "reserve paid only the one loan");
        assertEq(r.usdceGain, 0, "no USDI minted, no USDC.e redeemed");
        assertEq(r.secondaryReserveLost, 0, "secondary reserve untouched");
        // Every other vault of the same minter has no collateral and no debt.
        // (vaults 41..44 are the ones the attack borrowed on; the offline fork state only
        // holds the vaults the attack touched)
        for (uint256 i = 1; i < 5; i++) {
            address v = IVaultControllerLike(VAULT_CONTROLLER).vaultAddress(ids[i]);
            assertEq(WRAPPER.balanceOf(v), 0, "other vault holds no Uni V3 value");
            assertEq(CONTROLLER.vaultBorrowingPower(ids[i]), 0, "other vault has no borrowing power");
            assertEq(IVaultLike(v).baseLiability(), 0, "other vault has no debt");
        }
        // The one loan is fully collateralised by the NFT sitting in vault 40.
        address vault40 = IVaultControllerLike(VAULT_CONTROLLER).vaultAddress(40);
        emit log_named_decimal_uint("  vault 40 Uni V3 value (USDi)", WRAPPER.balanceOf(vault40), 18);
        emit log_named_decimal_uint("  vault 40 liability (USDi)", IVaultControllerLike(VAULT_CONTROLLER).vaultLiability(40), 18);
        assertLe(IVaultControllerLike(VAULT_CONTROLLER).vaultLiability(40), CONTROLLER.vaultBorrowingPower(40));
    }

    function _mintPosition(address owner) internal returns (uint256 tokenId) {
        deal(OP_WETH, owner, 3 ether);
        vm.startPrank(owner);
        IERC20(OP_WETH).approve(NONFUNGIBLE_POSITION_MANAGER, 3 ether);
        (tokenId,,,) = INonfungiblePositionManager(NONFUNGIBLE_POSITION_MANAGER).mint(
            INonfungiblePositionManager.MintParams({
                token0: OP_WETH,
                token1: OP_USDC_E,
                fee: 500,
                tickLower: -199_310,
                tickUpper: -189_510,
                amount0Desired: 3 ether,
                amount1Desired: 0,
                amount0Min: 0,
                amount1Min: 0,
                recipient: owner,
                deadline: block.timestamp
            })
        );
        vm.stopPrank();
    }

    /// Vaults 40 and 41 of the historical minter, used here as an ordinary user's two vaults
    /// (the offline fork state holds them; vault 40 already has its VaultNft). Nothing of
    /// the attack is run in the functionality tests.
    function _twoVaults() internal view returns (address owner, uint96 id1, address v1, uint96 id2, address v2) {
        owner = ATTACK_CONTRACT;
        (id1, id2) = (40, 41);
        v1 = IVaultControllerLike(VAULT_CONTROLLER).vaultAddress(id1);
        v2 = IVaultControllerLike(VAULT_CONTROLLER).vaultAddress(id2);
    }

    /// Patched: an honest user's deposit still counts in full for the vault it went into,
    /// that vault can borrow against it, and a second vault of the same user cannot.
    function test_patched_depositBacksOnlyItsOwnVault() public {
        _applyPatch();
        (address user, uint96 id1, address v1, uint96 id2, address v2) = _twoVaults();
        uint256 tokenId = _mintPosition(user);

        vm.startPrank(user);
        IERC721(NONFUNGIBLE_POSITION_MANAGER).approve(UNIV3_COLLATERAL_TOKEN, tokenId);
        IUniv3CollateralToken(UNIV3_COLLATERAL_TOKEN).deposit(tokenId, id1);
        vm.stopPrank();

        uint256 value1 = WRAPPER.balanceOf(v1);
        uint256 power1 = CONTROLLER.vaultBorrowingPower(id1);
        emit log_named_decimal_uint("patched: deposit vault Uni V3 value (USDi)", value1, 18);
        emit log_named_decimal_uint("patched: deposit vault borrowing power (USDi)", power1, 18);
        assertGt(value1, 0, "the deposit is valued");
        assertGt(power1, 0, "the deposit vault can borrow");
        assertEq(WRAPPER.balanceOf(v2), 0, "the second vault holds nothing");
        assertEq(CONTROLLER.vaultBorrowingPower(id2), 0, "the second vault cannot borrow");
        assertEq(
            IERC721(NONFUNGIBLE_POSITION_MANAGER).ownerOf(tokenId),
            INftVaultControllerLike(WRAPPER._nftVaultController()).NftVaultAddress(id1),
            "NFT custodied by the deposit vault's VaultNft"
        );

        uint256 borrow = power1 / 1e12;
        uint256 before = IERC20(OP_USDC).balanceOf(user);
        vm.prank(user);
        CONTROLLER.borrowUSDCto(id1, uint192(borrow), user);
        assertEq(IERC20(OP_USDC).balanceOf(user) - before, borrow, "borrow against the real collateral works");

        vm.prank(user);
        vm.expectRevert("vault insolvent");
        CONTROLLER.borrowUSDCto(id2, 1, user);
    }

    /// NftVaultController._CollateralToken_underlying[Univ3CollateralToken] (mapping at slot 107
    /// of the NftVaultController proxy 0xd583…4cd3). The attack never withdraws, so the offline
    /// fork state does not hold this slot. Value = the real on-chain storage at block 149,373,832
    /// (eth_getStorageAt on Optimism): the NonfungiblePositionManager, set by registerUnderlying().
    function _loadNftVaultControllerRegistration() internal {
        address nftc = WRAPPER._nftVaultController();
        bytes32 slot = keccak256(abi.encode(UNIV3_COLLATERAL_TOKEN, uint256(107)));
        if (vm.load(nftc, slot) == bytes32(0)) {
            vm.store(nftc, slot, bytes32(uint256(uint160(NONFUNGIBLE_POSITION_MANAGER))));
        }
    }

    /// Vault 40's VaultNft (0x2446…4cfA), the contract that custodies the deposited NFT. The
    /// attack only sends the NFT to it, so the offline fork state has neither its code nor its
    /// storage. Both are the real on-chain values at block 149,373,832 (eth_getCode /
    /// eth_getStorageAt on Optimism); the three slots are its constructor arguments: VaultInfo
    /// (id 40, vault 0xFa09…0234), the NftVaultController proxy and the VaultController proxy.
    address constant VAULT_NFT_40 = 0x24460f76C17eA8e0F00B136Ce0756b2B5Ec64cfA;
    bytes constant VAULT_NFT_RUNTIME =
        hex"608060405234801561001057600080fd5b50600436106100885760003560e01c80639b5043871161005b5780639b5043"
        hex"8714610132578063a10ecfb314610145578063af640d0f14610158578063dd3f95261461017357600080fd5b80630fe3"
        hex"65361461008d57806335369662146100be57806346a9aee01461010a5780638d3c100a1461011f575b600080fd5b6000"
        hex"54600160601b90046001600160a01b03165b6040516001600160a01b0390911681526020015b60405180910390f35b60"
        hex"00546100e3906001600160601b03811690600160601b90046001600160a01b031682565b604080516001600160601b03"
        hex"90931683526001600160a01b039091166020830152016100b5565b61011d610118366004610502565b610186565b005b"
        hex"61011d61012d366004610543565b61025b565b61011d610140366004610502565b610487565b6001546100a190600160"
        hex"0160a01b031681565b6000546040516001600160601b0390911681526020016100b5565b6002546100a1906001600160"
        hex"a01b031681565b6001546001600160a01b0316336001600160a01b0316146101ee5760405162461bcd60e51b81526020"
        hex"6004820152601d60248201527f73656e646572206e6f74204e66745661756c74436f6e74726f6c6c6572000000604482"
        hex"01526064015b60405180910390fd5b6040516323b872dd60e01b81523060048201526001600160a01b03838116602483"
        hex"0152604482018390528416906323b872dd90606401600060405180830381600087803b15801561023e57600080fd5b50"
        hex"5af1158015610252573d6000803e3d6000fd5b50505050505050565b60008001600c9054906101000a90046001600160"
        hex"a01b03166001600160a01b031663075461726040518163ffffffff1660e01b815260040160206040518083038186803b"
        hex"1580156102ab57600080fd5b505afa1580156102bf573d6000803e3d6000fd5b505050506040513d601f19601f820116"
        hex"820180604052508101906102e39190610573565b6001600160a01b0316336001600160a01b0316146103375760405162"
        hex"461bcd60e51b815260206004820152601160248201527039b2b73232b9103737ba1036b4b73a32b960791b6044820152"
        hex"6064016101e5565b6001546040805163352148a760e11b815290516000926001600160a01b031691636a42914e916004"
        hex"808301926020929190829003018186803b15801561037c57600080fd5b505afa158015610390573d6000803e3d6000fd"
        hex"5b505050506040513d601f19601f820116820180604052508101906103b49190610573565b6040805160808101825285"
        hex"81526001600160a01b03858116602083019081526fffffffffffffffffffffffffffffffff8385018181526060850182"
        hex"8152955163fc6f786560e01b815294516004860152915183166024850152905181166044840152925190921660648201"
        hex"5291925082169063fc6f7865906084016040805180830381600087803b15801561044857600080fd5b505af115801561"
        hex"045c573d6000803e3d6000fd5b505050506040513d601f19601f82011682018060405250810190610480919061059756"
        hex"5b5050505050565b6002546001600160a01b0316336001600160a01b0316146101ee5760405162461bcd60e51b815260"
        hex"206004820152601a60248201527f73656e646572206e6f74205661756c74436f6e74726f6c6c65720000000000006044"
        hex"8201526064016101e5565b6001600160a01b03811681146104ff57600080fd5b50565b60008060006060848603121561"
        hex"051757600080fd5b8335610522816104ea565b92506020840135610532816104ea565b92959294505050604091909101"
        hex"3590565b6000806040838503121561055657600080fd5b823591506020830135610568816104ea565b80915050925092"
        hex"9050565b60006020828403121561058557600080fd5b8151610590816104ea565b9392505050565b6000806040838503"
        hex"12156105aa57600080fd5b50508051602090910151909290915056fea26469706673582212209fc950255033e9a8274c"
        hex"3844b8f2273eed56f9f8f59edcfd371f117b0f57d05c64736f6c63430008090033";

    function _loadVaultNft40() internal {
        if (VAULT_NFT_40.code.length != 0) return;
        vm.etch(VAULT_NFT_40, VAULT_NFT_RUNTIME);
        vm.store(VAULT_NFT_40, bytes32(uint256(0)), 0xfa0924675ff8613683d6c988c59469eacf470234000000000000000000000028);
        vm.store(VAULT_NFT_40, bytes32(uint256(1)), bytes32(uint256(uint160(WRAPPER._nftVaultController()))));
        vm.store(VAULT_NFT_40, bytes32(uint256(2)), bytes32(uint256(uint160(VAULT_CONTROLLER))));
    }

    /// Patched: the vault's withdraw path (Vault.withdrawErc20 -> Univ3CollateralToken.transfer)
    /// reads the same per-vault list and returns the NFT to its owner.
    function test_patched_withdrawReturnsPosition() public {
        _applyPatch();
        _loadNftVaultControllerRegistration();
        _loadVaultNft40();
        (address user, uint96 id1, address v1,,) = _twoVaults();
        uint256 tokenId = _mintPosition(user);

        vm.startPrank(user);
        IERC721(NONFUNGIBLE_POSITION_MANAGER).approve(UNIV3_COLLATERAL_TOKEN, tokenId);
        IUniv3CollateralToken(UNIV3_COLLATERAL_TOKEN).deposit(tokenId, id1);
        assertEq(IUniv3CollateralToken(UNIV3_COLLATERAL_TOKEN).depositedPositions(v1).length, 1);
        IVaultLike(v1).withdrawErc20(UNIV3_COLLATERAL_TOKEN, 0); // position index 0
        vm.stopPrank();

        assertEq(IERC721(NONFUNGIBLE_POSITION_MANAGER).ownerOf(tokenId), user, "NFT back with its owner");
        assertEq(IUniv3CollateralToken(UNIV3_COLLATERAL_TOKEN).depositedPositions(v1).length, 0, "list emptied");
        assertEq(WRAPPER.balanceOf(v1), 0, "vault value back to zero");
    }
}
