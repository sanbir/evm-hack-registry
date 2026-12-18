// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {
    FactoryFeeAttack,
    ATTACKER,
    VICTIM_FACTORY,
    POSITION_MANAGER,
    HISTORICAL_ETH_PROFIT
} from "./InitcodeFactoryFees_exp.sol";

// Patch verification for the InitcodeFactory collectFees() drain (Ethereum, June 2025).
//
// The fix (patch/fix.diff): collectFees() requires `token1 == WETH` after its WETH-first
// swap, before it trusts `IToken(token0).creator()` or any token balance. The patched
// runtime in patch/runtime/<address>.hex is the patched source (patch/src/factory.sol)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2025-06-InitcodeFactoryFees_exp --match-path test/InitcodeFactoryFees_patch.sol -vv

interface IFactory {
    function collectFees(uint256 tokenId) external returns (uint256 amount0, uint256 amount1);
    function deployCoin(string memory _name, string memory _symbol, string memory _metadata, bytes32 salt)
        external
        payable;
    function tokenCount() external view returns (uint256);
    /// Only the head of the TokenInfo tuple: tokenAddress, name/symbol offsets, deployer.
    function deployedTokens(uint256) external view returns (address, uint256, uint256, address);
}

interface IPositionManagerView {
    function ownerOf(uint256 tokenId) external view returns (address);
    /// Only the first four fields of the position: nonce, operator, token0, token1.
    function positions(uint256 tokenId) external view returns (uint96, address, address, address);
}

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
}

address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
address constant UNISWAP_V3_FACTORY = 0x1F98431c8aD98523631AE4a59f267346ea31F984;

/// The local anvil state of this PoC is a sparse dump of what the exploit touched, and the
/// exploit never touches WETH. For the functionality test only, a minimal WETH9 (same
/// deposit / withdraw / ERC-20 semantics) is etched at the WETH address.
contract MinimalWETH9 {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    receive() external payable {
        deposit();
    }

    function deposit() public payable {
        balanceOf[msg.sender] += msg.value;
    }

    function withdraw(uint256 wad) external {
        require(balanceOf[msg.sender] >= wad);
        balanceOf[msg.sender] -= wad;
        payable(msg.sender).transfer(wad);
    }

    function approve(address guy, uint256 wad) external returns (bool) {
        allowance[msg.sender][guy] = wad;
        return true;
    }

    function transfer(address dst, uint256 wad) external returns (bool) {
        return transferFrom(msg.sender, dst, wad);
    }

    function transferFrom(address src, address dst, uint256 wad) public returns (bool) {
        require(balanceOf[src] >= wad);
        if (src != msg.sender && allowance[src][msg.sender] != type(uint256).max) {
            require(allowance[src][msg.sender] >= wad);
            allowance[src][msg.sender] -= wad;
        }
        balanceOf[src] -= wad;
        balanceOf[dst] += wad;
        return true;
    }
}

contract InitcodeFactoryFeesPatchTest is Test {
    bytes32 constant SALT = keccak256("InitcodeFactoryFees_patch");
    string constant PATCHED_RUNTIME = "patch/runtime/0x930f9fa91e1e46d8e44abc3517e2965c6f9c4763.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 22_801_926);
        vm.roll(22_801_927);
        vm.warp(0x685fb053);
        vm.label(VICTIM_FACTORY, "Victim Factory");
        vm.label(ATTACKER, "Attacker");
    }

    function _applyPatch() internal {
        vm.etch(VICTIM_FACTORY, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The anvil dump stores code 0x00 at the test contract's first CREATE address (and at the
    /// historical fake-token and pool addresses derived from it), so a plain `new` hits
    /// CreateCollision. The same attack contract is deployed with CREATE2 instead; its fake
    /// tokens and pool then get fresh addresses. Nothing else about the attack changes.
    function _deployAttack() internal returns (FactoryFeeAttack) {
        return new FactoryFeeAttack{salt: SALT}(ATTACKER);
    }

    function _deployed(uint256 i) internal view returns (address coin, address deployer) {
        (coin,,, deployer) = IFactory(VICTIM_FACTORY).deployedTokens(i);
    }

    function _pair(uint256 tokenId) internal view returns (address t0, address t1) {
        (,, t0, t1) = IPositionManagerView(POSITION_MANAGER).positions(tokenId);
    }

    /// Control: the unpatched Factory pays the attacker 0.9793 ETH of its own balance.
    function test_vulnerable_drainsFactoryEth() public {
        uint256 attackerBefore = ATTACKER.balance;
        uint256 factoryBefore = VICTIM_FACTORY.balance;

        FactoryFeeAttack attack = _deployAttack();
        vm.prank(ATTACKER);
        attack.execute();

        emit log_named_decimal_uint("vulnerable: attacker profit (ETH)", ATTACKER.balance - attackerBefore, 18);
        emit log_named_decimal_uint("vulnerable: Factory ETH lost", factoryBefore - VICTIM_FACTORY.balance, 18);
        assertEq(ATTACKER.balance - attackerBefore, HISTORICAL_ETH_PROFIT, "historical profit");
        assertEq(factoryBefore - VICTIM_FACTORY.balance, HISTORICAL_ETH_PROFIT, "paid from the Factory's ETH");
    }

    /// The patched Factory: the same attack reverts at the WETH check and nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 attackerBefore = ATTACKER.balance;
        uint256 factoryBefore = VICTIM_FACTORY.balance;

        FactoryFeeAttack attack = _deployAttack();
        vm.prank(ATTACKER);
        vm.expectRevert(bytes("token1 is not WETH"));
        attack.execute();

        emit log_named_decimal_uint("patched: attacker profit (ETH)", ATTACKER.balance - attackerBefore, 18);
        emit log_named_decimal_uint("patched: Factory ETH after", VICTIM_FACTORY.balance, 18);
        assertEq(ATTACKER.balance, attackerBefore, "attacker gains nothing");
        assertEq(VICTIM_FACTORY.balance, factoryBefore, "Factory keeps its ETH");
    }

    /// The patch keeps the launchpad working: a creator deploys a coin with an initial buy,
    /// and collectFees() pays them half of the real WETH fees in ETH, leaving the rest and
    /// the Factory's existing ETH in place.
    function test_patched_creatorCollectsRealWethFees() public {
        _applyPatch();
        MinimalWETH9 weth = new MinimalWETH9{salt: SALT}();
        vm.etch(WETH, address(weth).code);
        vm.label(WETH, "WETH");
        // The dump only holds the fee-500 entry of UniswapV3Factory.feeAmountTickSpacing (slot 4).
        // Restore the real fee-10000 entry (tickSpacing 200, set in its constructor) that
        // deployCoin's 1% pool needs.
        vm.store(UNISWAP_V3_FACTORY, keccak256(abi.encode(uint256(10_000), uint256(4))), bytes32(uint256(200)));

        address creator = makeAddr("creator");
        vm.deal(creator, 1 ether);
        uint256 factoryEthBefore = VICTIM_FACTORY.balance;

        // deployCoin: Token + 1% coin/WETH pool + Factory-owned LP NFT + a 0.05 ETH buy (no tax).
        vm.recordLogs();
        vm.prank(creator);
        IFactory(VICTIM_FACTORY).deployCoin{value: 0.05 ether}("Honest Coin", "HONEST", "", bytes32(uint256(1)));

        (address coin, address deployer) = _deployed(0);
        assertEq(deployer, creator, "Factory records the creator");
        assertGt(IERC20Min(coin).balanceOf(creator), 0, "creator received the coins it bought");

        // The LP NFT minted to the Factory: ERC-721 Transfer(0 -> Factory, tokenId) from the manager.
        uint256 tokenId;
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; i++) {
            if (
                logs[i].emitter == POSITION_MANAGER && logs[i].topics.length == 4
                    && logs[i].topics[0] == keccak256("Transfer(address,address,uint256)")
            ) tokenId = uint256(logs[i].topics[3]);
        }
        assertGt(tokenId, 0, "LP NFT minted");
        assertEq(IPositionManagerView(POSITION_MANAGER).ownerOf(tokenId), VICTIM_FACTORY, "Factory owns the LP");
        (address t0, address t1) = _pair(tokenId);
        assertTrue((t0 == coin && t1 == WETH) || (t0 == WETH && t1 == coin), "coin/WETH position");

        uint256 creatorEthBefore = creator.balance;
        vm.prank(creator);
        (, uint256 collectedWeth) = IFactory(VICTIM_FACTORY).collectFees(tokenId);

        emit log_named_decimal_uint("patched: WETH fees collected", collectedWeth, 18);
        emit log_named_decimal_uint("patched: ETH paid to creator", creator.balance - creatorEthBefore, 18);
        assertGt(collectedWeth, 0, "the 1% pool fee on the buy is collected");
        assertEq(creator.balance - creatorEthBefore, collectedWeth / 2, "creator gets half the WETH fees as ETH");
        assertEq(VICTIM_FACTORY.balance, factoryEthBefore, "Factory's own ETH is untouched");
        assertEq(IERC20Min(WETH).balanceOf(VICTIM_FACTORY), collectedWeth - collectedWeth / 2, "other half stays");
    }
}
