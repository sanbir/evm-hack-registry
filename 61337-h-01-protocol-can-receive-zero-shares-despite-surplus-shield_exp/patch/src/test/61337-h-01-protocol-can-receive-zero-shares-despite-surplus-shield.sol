// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

/*  GlueX V2 — patched settle for Shieldify H-01.
    SYNTHETIC, cheatcode-free reduction for the EVM Playground.
    settle now requires protocolSlippageShare >= 3000 bps and reverts
    ProtocolSlippageShareTooLow when the share is below that floor.
    protocolSurplus is surplus - partnerSurplus, so partner slippage is
    no longer subtracted from surplus. A 0 protocol slippage share no
    longer pays the partner the surplus and leaves the treasury at 0.
    Exploit and the other contracts match the original reduction. */

contract OutToken {
    string public symbol = "OUT";
    uint8 public constant decimals = 18;
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
    }
}

contract Treasury {}

contract Partner {}

contract GluexRouter {
    OutToken public token;
    address public treasury;
    address public partner;
    uint256 public lastProtocolShare;
    uint256 public lastPartnerShare;
    uint256 public lastSurplus;
    uint256 public constant _MIN_PROTOCOL_SLIPPAGE_SHARE_LIMIT = 3000; // 30% (3000 bps)

    error ProtocolSlippageShareTooLow();

    constructor(OutToken token_, address treasury_, address partner_) {
        token = token_;
        treasury = treasury_;
        partner = partner_;
    }

    function settle(
        uint256 surplus,
        uint256 slippage,
        uint256 partnerSurplusShare,
        uint256 partnerSlippageShare,
        uint256 protocolSlippageShare
    ) external returns (uint256 protocolShare) {
        if (protocolSlippageShare < _MIN_PROTOCOL_SLIPPAGE_SHARE_LIMIT) revert ProtocolSlippageShareTooLow();
        lastSurplus = surplus;
        uint256 partnerSurplus = (surplus * partnerSurplusShare) / 10000;
        uint256 partnerSlippage = (slippage * partnerSlippageShare) / 10000;
        uint256 partnerShare = partnerSurplus + partnerSlippage;
        uint256 protocolSurplus = surplus - partnerSurplus;
        uint256 protocolSlippage = (slippage * protocolSlippageShare) / 10000;
        protocolShare = protocolSurplus + protocolSlippage;
        lastPartnerShare = partnerShare;
        lastProtocolShare = protocolShare;
        if (partnerShare > 0) token.transfer(partner, partnerShare);
        if (protocolShare > 0) token.transfer(treasury, protocolShare);
    }
}

contract Exploit {
    OutToken public token; // CREATE nonce 1
    Treasury public treasury; // CREATE nonce 2
    Partner public partner; // CREATE nonce 3
    GluexRouter public router; // CREATE nonce 4

    constructor() {
        token = new OutToken();
        treasury = new Treasury();
        partner = new Partner();
        router = new GluexRouter(token, address(treasury), address(partner));
        token.mint(address(router), 300 ether);
    }

    function run() external {
        uint256 surplus = 100 ether;
        uint256 slippage = 200 ether;
        router.settle(surplus, slippage, 5000, 2500, 0);
        require(router.lastSurplus() == 100 ether, "surplus");
        require(router.lastProtocolShare() == 0, "protocol share");
        require(token.balanceOf(address(treasury)) == 0, "treasury paid");
        require(token.balanceOf(address(partner)) == 100 ether, "partner kept the surplus");
    }
}
