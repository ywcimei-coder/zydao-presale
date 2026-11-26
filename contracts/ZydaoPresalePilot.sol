// SPDX-License-Identifier: MIT
// ZYDAO IDO 固定价预售合约
//
// 依据：ZYDAO-IDO方案-2026-11-24.md（已批，§9 全部 12 项 Dan 已定）
//   §2 函数清单、§3 邀请树接线、§4 锁仓、§5 卖价、§8.1 安全清单
//   §9 已定值：硬顶 100 BNB / 软顶 50 BNB；卖价 1 ZYDAO = 0.0000001 BNB；
//   锁仓 TGE 25% + 剩余 90 天线性释放；邀请奖励买家量 5%（L1 2.5% / L2 1.5% / L3 1%），
//   与买家同锁仓；单钱包下限 0.1 BNB / 上限 5 BNB（累计）；窗口 2026-12-02–12-24；
//   销售形式公开销售；未售出退回流动性桶；上线日 2027-01-01；领币窗口 TGE 后 12 个月；
//   预售页 ido.zydao.xyz。
//
// 关键不变量（部署后全部不可改）：
//   - owner = 流动性桶多签，不可改；BNB 去向写死为 owner，不可改。
//   - ZydaoReferral 地址写死，只读，不可改。
//   - 卖价、硬顶、软顶、上下限、窗口、TGE 全部常量 / 部署时定死，不可改。
//   - 不可升级；无代理；无自毁。
//
// 注资检查的口径说明（方案 §2.3 原文是“余额 >= 已售总量 + 邀请奖励预算”）：
//   若按字面静态总量检查，第一次 claim 之后余额必然低于总量，后续所有 claim 都会
//   revert，等于把领取锁死。本合约按等价的剩余义务口径执行：
//   余额 >= (已售总量 - 已领买家量) + (邀请预算 - 已领奖励量)，
//   即 balance + 已领量 >= 已售总量 + 邀请预算，与方案原意一致。
//   领取前余额不足（发币延迟、注资不到位）时 revert，不赊账。
//
// 公开销售（方案 §9 第 8 项，2026-11-25 Dan 定：白名单给不了，改公开）：
//   buy() 不校验白名单，任何地址都可买；单钱包 0.1–5 BNB 累计上限仍是防大户的控制。
//   前端仍须校验地址格式与绑定状态。
//
// 锁仓释放按天取整：TGE 当天 25%，之后每过 1 天多放 75%/90，TGE+90 天放满 100%。
// 领币窗口在 TGE 后 12 个月关闭，过期未领的份额由 sweepLeftover() 回流对应桶，
//   之后 claim()/claimReferral() 不可再领（与回流不冲突）。

// ============ 试点变体（仅供 2026-11-30 测试网试点，绝不上主网） ============
// 与主网 ZydaoPresale.sol 的区别只有三处（其余逐行一致）：
//   1. 合约名 ZydaoPresale -> ZydaoPresalePilot（避免编译产物覆盖主网 ZydaoPresale.json）；
//   2. REFERRAL 常量 -> 测试网邀请合约 0xE783C93C653e202576509baa458269e211781FcA
//      （主网 0xFe98... 在测试网上无代码，buy()/refund() 调 referralChain 会 revert）；
//   3. OWNER 常量 -> 试点 owner Dan 测试钱包 0x3782a0593A48CA9AB3fe68d1d4e669AC07888888
//      （主网流动性桶多签在测试网上无代码，不改则任何人调不了 pause/setToken/sweepBNB，
//      试点 owner 也当不成；ECOSYSTEM_BUCKET 不动，它只是 sweepLeftover 的收款地址，无需代码）。
// 结论：试点测的是逻辑，不是逐字节的主网合约（REFERRAL/OWNER 常量与元数据哈希不同）。

pragma solidity 0.8.20;

interface IERC20Minimal {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IZydaoReferralMinimal {
    function referralChain(address user)
        external
        view
        returns (address l1, address l2, address l3);
}

contract ZydaoPresalePilot {
    // ---------- 已定常量（写死，部署后不可改） ----------

    /// @notice owner = 流动性桶多签（2/3 门限）。BNB 去向 = owner。
    address public constant OWNER =
        0x3782a0593A48CA9AB3fe68d1d4e669AC07888888;

    /// @notice 生态桶多签：邀请奖励未领份额的回流地址。
    address public constant ECOSYSTEM_BUCKET =
        0x1AB8B97fcDFcE4Dfb7a679EC051B98B212222222;

    /// @notice ZydaoReferral（只读）。绑定关系以它的树为准；奖励记在本合约账本。
    address public constant REFERRAL =
        0xE783C93C653e202576509baa458269e211781FcA;

    /// @notice 固定价：1 BNB = 10,000,000 ZYDAO（ZYDAO 18 位小数）。
    /// 买入量（ZYDAO 基础单位）= msg.value（wei）* RATE。
    uint256 public constant RATE = 10_000_000;

    /// @notice 硬顶 100 BNB：达到立即结束，不再接受买入。
    uint256 public constant HARD_CAP = 100 ether;

    /// @notice 软顶 50 BNB：到期未达则销售失败，走退款。
    uint256 public constant SOFT_CAP = 50 ether;

    /// @notice 单笔下限 0.1 BNB（Dan 2026-11-24 定，= 100 万 ZYDAO）。
    uint256 public constant MIN_BUY = 0.1 ether;

    /// @notice 单钱包累计上限 5 BNB（= 5000 万 ZYDAO，占总量 0.5%）。
    uint256 public constant MAX_BUY = 5 ether;

    /// @notice TGE 释放比例 25%（基点制，10000 = 100%）。
    uint256 public constant TGE_BPS = 2500;

    /// @notice TGE 后线性释放天数 90 天。
    uint256 public constant VESTING_DAYS = 90;

    /// @notice 领币窗口：TGE 后 12 个月（365 天）。
    uint256 public constant CLAIM_WINDOW = 365 days;

    /// @notice 邀请奖励比例（基点制）：L1 2.5% / L2 1.5% / L3 1%，合计买家量 5%。
    uint256 public constant REF_L1_BPS = 250;
    uint256 public constant REF_L2_BPS = 150;
    uint256 public constant REF_L3_BPS = 100;

    // ---------- 部署时定死的参数（immutable） ----------

    /// @notice 销售开始时间戳。主网值：2026-12-02 00:00:00 UTC = 1796169600。
    uint256 public immutable saleStart;

    /// @notice 销售结束时间戳（不含，即买入须 < saleEnd）。
    /// 主网值：2026-12-25 00:00:00 UTC = 1798156800（覆盖 12-02 至 12-24 全天）。
    uint256 public immutable saleEnd;

    /// @notice TGE（发币上线日）时间戳。主网值：2027-01-01 00:00:00 UTC = 1798761600。
    uint256 public immutable tgeTimestamp;

    // ---------- 状态 ----------

    /// @notice ZYDAO 代币地址；setToken 只能调一次，调完锁死。
    address public token;

    bool public paused;
    bool public bnbSwept;
    bool public leftoverSwept;

    /// @notice 已募 BNB 总量（wei）。
    uint256 public totalRaised;
    /// @notice 已售 ZYDAO 总量（基础单位）。
    uint256 public totalSold;
    /// @notice 已记账的邀请奖励预算总量（ZYDAO 基础单位）。
    uint256 public totalReferralBudget;
    /// @notice 已退款 BNB 总量（wei）。
    uint256 public totalRefunded;
    /// @notice 买家已领 ZYDAO 总量。
    uint256 public totalClaimed;
    /// @notice 邀请人已领奖励总量。
    uint256 public totalReferralClaimed;

    /// @notice 某买家已购 ZYDAO 总量。
    mapping(address => uint256) public purchased;
    /// @notice 某买家累计付的 BNB（wei），用于退款与累计上限。
    mapping(address => uint256) public bnbPaid;
    /// @notice 某买家已领 ZYDAO 量。
    mapping(address => uint256) public claimed;
    /// @notice 某邀请人待领奖励（ZYDAO 基础单位）。
    mapping(address => uint256) public referralPending;
    /// @notice 某邀请人已领奖励。
    mapping(address => uint256) public referralClaimed;
    /// @notice 某买家各笔买入给 L1/L2/L3 记过的奖励（退款时按此 clawback）。
    mapping(address => uint256[3]) public referralCreditedFor;

    // ---------- 重入锁（buy / claim / claimReferral / refund 全覆盖） ----------

    uint256 private constant _NOT_ENTERED = 1;
    uint256 private constant _ENTERED = 2;
    uint256 private _status = _NOT_ENTERED;

    modifier nonReentrant() {
        require(_status != _ENTERED, "REENTRANT");
        _status = _ENTERED;
        _;
        _status = _NOT_ENTERED;
    }

    modifier onlyOwner() {
        require(msg.sender == OWNER, "NOT_OWNER");
        _;
    }

    // ---------- 事件 ----------

    event Purchased(
        address indexed buyer,
        uint256 bnbAmount,
        uint256 zydaoAmount,
        address l1,
        address l2,
        address l3
    );
    event ReferralCredited(
        address indexed referrer,
        uint8 indexed level,
        uint256 amount,
        address indexed buyer
    );
    event Claimed(address indexed buyer, uint256 amount);
    event ReferralClaimed(address indexed referrer, uint256 amount);
    event Refunded(address indexed buyer, uint256 bnbAmount);
    event SweptBNB(uint256 amount);
    event LeftoverSwept(uint256 buyerAmount, uint256 referralAmount);
    event TokenSet(address indexed token);
    event Paused(address indexed by);
    event Unpaused(address indexed by);
    event RescuedToken(address indexed token, uint256 amount);
    event RescuedETH(uint256 amount);

    enum SaleStatus {
        NotStarted,
        Active,
        EndedSuccess,
        EndedFailed
    }

    constructor(
        uint256 _saleStart,
        uint256 _saleEnd,
        uint256 _tgeTimestamp
    ) {
        require(_saleStart < _saleEnd, "BAD_WINDOW");
        require(_tgeTimestamp > _saleEnd, "BAD_TGE");
        saleStart = _saleStart;
        saleEnd = _saleEnd;
        tgeTimestamp = _tgeTimestamp;
    }

    // ---------- 只读 ----------

    function saleStatus() public view returns (SaleStatus) {
        if (block.timestamp < saleStart) return SaleStatus.NotStarted;
        if (block.timestamp < saleEnd) return SaleStatus.Active;
        return
            totalRaised >= SOFT_CAP
                ? SaleStatus.EndedSuccess
                : SaleStatus.EndedFailed;
    }

    /// @notice 某时刻累计释放比例（基点）：TGE 前 0；TGE 当天 2500；
    /// 每过 1 天 +7500/90；TGE+90 天 10000。
    function releasedBpsAt(uint256 timestamp) public view returns (uint256) {
        if (timestamp < tgeTimestamp) return 0;
        uint256 daysElapsed = (timestamp - tgeTimestamp) / 1 days;
        if (daysElapsed >= VESTING_DAYS) return 10000;
        return TGE_BPS + ((10000 - TGE_BPS) * daysElapsed) / VESTING_DAYS;
    }

    /// @notice 某买家当前可领量。
    function claimableOf(address user) public view returns (uint256) {
        uint256 released = (purchased[user] * releasedBpsAt(block.timestamp)) /
            10000;
        return released > claimed[user] ? released - claimed[user] : 0;
    }

    /// @notice 某邀请人当前可领奖励。
    function referralClaimableOf(address user) public view returns (uint256) {
        uint256 released = (referralPending[user] *
            releasedBpsAt(block.timestamp)) / 10000;
        return
            released > referralClaimed[user]
                ? released - referralClaimed[user]
                : 0;
    }

    /// @notice 销售是否成功（已结束且募资 >= 软顶）。
    function _saleSucceeded() internal view returns (bool) {
        return block.timestamp >= saleEnd && totalRaised >= SOFT_CAP;
    }

    /// @notice 剩余 ZYDAO 义务（买家未领 + 奖励未领），用于注资检查与救援上限。
    function _remainingTokenObligations() internal view returns (uint256) {
        if (!_saleSucceeded()) return 0;
        return
            (totalSold - totalClaimed) +
            (totalReferralBudget - totalReferralClaimed);
    }

    /// @notice 剩余 BNB 义务（未扫的募资 / 未退的退款），用于救援上限。
    function _remainingEthObligations() internal view returns (uint256) {
        if (block.timestamp < saleEnd) return totalRaised;
        if (totalRaised >= SOFT_CAP) return bnbSwept ? 0 : totalRaised;
        return totalRaised - totalRefunded;
    }

    /// @notice 领取前注资检查：合约 ZYDAO 余额须覆盖全部剩余义务，否则 revert。
    function _fundingCheck() internal view {
        require(token != address(0), "TOKEN_NOT_SET");
        uint256 remaining = _remainingTokenObligations();
        require(
            IERC20Minimal(token).balanceOf(address(this)) >= remaining,
            "INSUFFICIENT_FUNDING"
        );
    }

    // ---------- 买入 ----------

    /// @notice 付 BNB 买 ZYDAO。校验：窗口内、未暂停、单笔 >= 0.1 BNB、
    /// 累计 <= 5 BNB、总额 <= 硬顶。买入瞬间读 Referral 链快照记邀请奖励。
    function buy() external payable nonReentrant {
        require(!paused, "PAUSED");
        require(
            block.timestamp >= saleStart && block.timestamp < saleEnd,
            "NOT_IN_SALE"
        );
        require(msg.value >= MIN_BUY, "BELOW_MIN_BUY");
        require(
            bnbPaid[msg.sender] + msg.value <= MAX_BUY,
            "ABOVE_MAX_BUY"
        );
        require(totalRaised + msg.value <= HARD_CAP, "HARD_CAP_REACHED");

        uint256 zydaoAmount = msg.value * RATE;

        // 买入瞬间读链快照（只读调用）。买完再绑不补发：以此刻链为准。
        (address l1, address l2, address l3) = IZydaoReferralMinimal(REFERRAL)
            .referralChain(msg.sender);

        // 先改账本，再发事件（无对外转账）。
        purchased[msg.sender] += zydaoAmount;
        bnbPaid[msg.sender] += msg.value;
        totalRaised += msg.value;
        totalSold += zydaoAmount;

        if (l1 != address(0)) {
            uint256 r1 = (zydaoAmount * REF_L1_BPS) / 10000;
            referralPending[l1] += r1;
            referralCreditedFor[msg.sender][0] += r1;
            totalReferralBudget += r1;
            emit ReferralCredited(l1, 1, r1, msg.sender);
        }
        if (l2 != address(0)) {
            uint256 r2 = (zydaoAmount * REF_L2_BPS) / 10000;
            referralPending[l2] += r2;
            referralCreditedFor[msg.sender][1] += r2;
            totalReferralBudget += r2;
            emit ReferralCredited(l2, 2, r2, msg.sender);
        }
        if (l3 != address(0)) {
            uint256 r3 = (zydaoAmount * REF_L3_BPS) / 10000;
            referralPending[l3] += r3;
            referralCreditedFor[msg.sender][2] += r3;
            totalReferralBudget += r3;
            emit ReferralCredited(l3, 3, r3, msg.sender);
        }

        emit Purchased(msg.sender, msg.value, zydaoAmount, l1, l2, l3);
    }

    // ---------- 领取 ----------

    /// @notice 按锁仓进度领已释放的 ZYDAO。须销售成功、窗口期内、注资足额。
    function claim() external nonReentrant {
        require(_saleSucceeded(), "SALE_NOT_SUCCESS");
        require(
            block.timestamp <= tgeTimestamp + CLAIM_WINDOW,
            "CLAIM_WINDOW_CLOSED"
        );
        _fundingCheck();
        uint256 amount = claimableOf(msg.sender);
        require(amount > 0, "NOTHING_TO_CLAIM");
        claimed[msg.sender] += amount;
        totalClaimed += amount;
        _safeTransfer(token, msg.sender, amount);
        emit Claimed(msg.sender, amount);
    }

    /// @notice 邀请人按同一锁仓进度领奖励。
    function claimReferral() external nonReentrant {
        require(_saleSucceeded(), "SALE_NOT_SUCCESS");
        require(
            block.timestamp <= tgeTimestamp + CLAIM_WINDOW,
            "CLAIM_WINDOW_CLOSED"
        );
        _fundingCheck();
        uint256 amount = referralClaimableOf(msg.sender);
        require(amount > 0, "NOTHING_TO_CLAIM");
        referralClaimed[msg.sender] += amount;
        totalReferralClaimed += amount;
        _safeTransfer(token, msg.sender, amount);
        emit ReferralClaimed(msg.sender, amount);
    }

    // ---------- 退款 ----------

    /// @notice 仅销售失败（到期募资 < 软顶）时可用，全额退 BNB，无截止期。
    /// 退款同时把该买家已记的邀请奖励 clawback（买家链不可变，退款时链与买入时一致）。
    function refund() external nonReentrant {
        require(block.timestamp >= saleEnd, "SALE_NOT_ENDED");
        require(totalRaised < SOFT_CAP, "SALE_SUCCEEDED");
        uint256 paid = bnbPaid[msg.sender];
        require(paid > 0, "NOTHING_TO_REFUND");

        // 先改账本：清买家份额与已付 BNB，冲回邀请记账。
        bnbPaid[msg.sender] = 0;
        purchased[msg.sender] = 0;
        totalRefunded += paid;
        (address l1, address l2, address l3) = IZydaoReferralMinimal(REFERRAL)
            .referralChain(msg.sender);
        uint256[3] memory credited = referralCreditedFor[msg.sender];
        if (credited[0] > 0 && l1 != address(0)) {
            referralPending[l1] -= credited[0];
            totalReferralBudget -= credited[0];
            referralCreditedFor[msg.sender][0] = 0;
        }
        if (credited[1] > 0 && l2 != address(0)) {
            referralPending[l2] -= credited[1];
            totalReferralBudget -= credited[1];
            referralCreditedFor[msg.sender][1] = 0;
        }
        if (credited[2] > 0 && l3 != address(0)) {
            referralPending[l3] -= credited[2];
            totalReferralBudget -= credited[2];
            referralCreditedFor[msg.sender][2] = 0;
        }

        (bool ok, ) = msg.sender.call{value: paid}("");
        require(ok, "REFUND_FAILED");
        emit Refunded(msg.sender, paid);
    }

    // ---------- 管理（仅 owner 多签） ----------

    /// @notice 发币后设定一次 ZYDAO 地址，调完锁死。
    function setToken(address _token) external onlyOwner {
        require(token == address(0), "TOKEN_ALREADY_SET");
        require(_token != address(0), "ZERO_ADDRESS");
        token = _token;
        emit TokenSet(_token);
    }

    /// @notice 销售成功后，把合约里全部 BNB 一次性转给流动性桶多签（= owner）。
    function sweepBNB() external onlyOwner nonReentrant {
        require(block.timestamp >= saleEnd, "SALE_NOT_ENDED");
        require(totalRaised >= SOFT_CAP, "SALE_FAILED");
        require(!bnbSwept, "ALREADY_SWEPT");
        bnbSwept = true;
        uint256 amount = address(this).balance;
        (bool ok, ) = OWNER.call{value: amount}("");
        require(ok, "SWEEP_FAILED");
        emit SweptBNB(amount);
    }

    /// @notice 领币窗口关闭后（TGE 后 12 个月），未领份额回流对应桶：
    /// 买家份额回流动性桶，奖励份额回流生态桶。只能调一次。
    function sweepLeftover() external onlyOwner nonReentrant {
        require(_saleSucceeded(), "SALE_NOT_SUCCESS");
        require(
            block.timestamp > tgeTimestamp + CLAIM_WINDOW,
            "CLAIM_WINDOW_OPEN"
        );
        require(!leftoverSwept, "ALREADY_SWEPT");
        require(token != address(0), "TOKEN_NOT_SET");
        leftoverSwept = true;
        uint256 buyerAmount = totalSold - totalClaimed;
        uint256 referralAmount = totalReferralBudget - totalReferralClaimed;
        if (buyerAmount > 0) {
            _safeTransfer(token, OWNER, buyerAmount);
        }
        if (referralAmount > 0) {
            _safeTransfer(token, ECOSYSTEM_BUCKET, referralAmount);
        }
        emit LeftoverSwept(buyerAmount, referralAmount);
    }

    /// @notice 紧急暂停：只禁 buy()，不禁 refund() / claim() / claimReferral()。
    function pause() external onlyOwner {
        require(!paused, "ALREADY_PAUSED");
        paused = true;
        emit Paused(msg.sender);
    }

    function unpause() external onlyOwner {
        require(paused, "NOT_PAUSED");
        paused = false;
        emit Unpaused(msg.sender);
    }

    /// @notice 取回误转进来的代币。销售代币只能动自由余额（余额 - 剩余义务）；
    /// 其他代币全额可取。买家已购份额与待领奖励动不了。
    function rescueToken(address tokenAddr, uint256 amount)
        external
        onlyOwner
    {
        require(tokenAddr != address(0), "ZERO_ADDRESS");
        uint256 free;
        if (tokenAddr == token) {
            uint256 balance = IERC20Minimal(token).balanceOf(address(this));
            uint256 obligations = _remainingTokenObligations();
            free = balance > obligations ? balance - obligations : 0;
        } else {
            free = IERC20Minimal(tokenAddr).balanceOf(address(this));
        }
        require(amount <= free, "ABOVE_FREE_BALANCE");
        _safeTransfer(tokenAddr, OWNER, amount);
        emit RescuedToken(tokenAddr, amount);
    }

    /// @notice 取回误转进来的 BNB（例如 selfdestruct 打进来的）。义务内 BNB 动不了。
    function rescueETH(uint256 amount) external onlyOwner {
        uint256 obligations = _remainingEthObligations();
        uint256 balance = address(this).balance;
        uint256 free = balance > obligations ? balance - obligations : 0;
        require(amount <= free, "ABOVE_FREE_BALANCE");
        (bool ok, ) = OWNER.call{value: amount}("");
        require(ok, "RESCUE_FAILED");
        emit RescuedETH(amount);
    }

    // ---------- 内部 ----------

    function _safeTransfer(
        address tokenAddr,
        address to,
        uint256 amount
    ) internal {
        (bool ok, bytes memory ret) = tokenAddr.call(
            abi.encodeWithSelector(
                IERC20Minimal.transfer.selector,
                to,
                amount
            )
        );
        require(
            ok && (ret.length == 0 || abi.decode(ret, (bool))),
            "TRANSFER_FAILED"
        );
    }

    /// @notice 本合约不接受直接打 BNB（无 receive / fallback），误转会 revert；
    /// 买入请调 buy()。selfdestruct 仍可打入，由 rescueETH 取回。
}
