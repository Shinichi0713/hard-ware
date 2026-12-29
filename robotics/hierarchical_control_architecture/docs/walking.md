ロボットに「進む方向・速度」を伝えて、実際に足を動かす制御は、**上位層（速度・方向指令）→ 中位層（歩行パターン・接地力計画）→ 下位層（関節トルク・位置制御）**という階層的アーキテクチャで実現されています。実用化されている主要手法を整理します。

---

## 1. MPC + WBC（四足歩行ロボットの主流）

現在の四足歩行ロボット（Boston Dynamics Spot、Unitree Go2、MIT Mini-Cheetah等）で最も広く使われているのが、**MPC（Model Predictive Control）**と**WBC（Whole Body Control）**の組み合わせです。

### 上位層：速度指令
```
目標速度 v_x, v_y, 角速度 ω → MPC
```

### 中位層：MPCによる接地力計画
MPCは「単一剛体モデル（ロボット全体を1つの質点と仮定）」を用いて、未来数ステップの**足先の接地力（Ground Reaction Force）**を最適化します。<source-chip title="Boston Dynamics Blog" url="https://bostondynamics.com/blog/starting-on-the-right-foot-with-reinforcement-learning/" />

### 下位層：WBCによる関節トルク計算
WBC（またはWBIC）は、MPCが計算した接地力と、体幹の姿勢・位置目標を同時に満たすように、**全身の関節トルク・加速度・速度・位置**をQP（二次計画法）で最適分配します。<source-chip title="arXiv" url="https://arxiv.org/pdf/1909.06586" />

```
速度指令 → MPC → 接地力プロファイル → WBC → 各脚の関節トルク
```

### 実用例
- **Boston Dynamics Spot**：複数のMPCを並列評のMPCを並列評価し、最適な歩行パターンを選択。平均転倒間隔は数百時間を達成。<source-chip title="Boston Dynamics Blog" url="https://bostondynamics.com/blog/starting-on-the-right-foot-with-reinforcement-learning/" />
- **Unitree Go1/Go2**：オープンソースのMPC+WBC実装が複数存在し、実機で動作確認済み。<source-chip title="GitHub" url="https://github.com/iit-DLSLab/Quadruped-PyMPC" />

---

## 2. ZMP + Preview制御（二足歩行ロボットの古典的実用手法）

Honda ASIMO、HRP-2等の二足歩行ロボットで実用化されたのが、**ZMP（Zero Moment Point）**を用いた制御です。

### 上位層：歩行速度指令
```
目標歩行速度 → 歩幅・歩行周期の決定
```

### 中位層：ZMP軌道の生成と修正
ZMPは「ロボットが転倒しないための地面反力の作用点」です。Preview制御理論を用いて、未来のZMP軌道を予測し、重心軌道を計算します。<source-chip title="Honda Technical Review" url="https://global.honda/en/technical-review/PDF/013-1/013-1_1e.pdf" />

### 下位層：逆運動学による足軌道
計算された重心軌道から、両足の足裏軌道を逆運動学で求め、関節角度指令を生成。

### 実用例：ASIMOの3層制御
Honda ASIMOでは以下の3つの制御を組み合わせています。<source-chip title="Honda Technical Review" url="https://global.honda/en/technical-review/PDF/013-1/013-1_1e.pdf" />

| 制御層 | 役割 |
|---|---|
| **接地反力制御** | 足首の6軸力センサでZMPを検出し、足首の角度を微調整して地面の凹凸を吸収 |
| **Desired ZMP制御** | 転倒リスク時に、目標ZMPを意図的にずらして姿勢を回復 |
| **フットランディング位置制御** | 次の着地位置を修正して、水平方向の外力に対応 |

---

## 3. CPG（Central Pattern Generator）（生体模倣的制御）

動物の脊髄にある神経振動子ネットワークを模した**CPG**は、六足・蛇型・魚型ロボット等で実用化されています。

### 上位層：高次パラメータ
```
速度指令 → オシレータの周波数・振幅・位相差を調整
```

### 中位層：オシレータネットワーク
複数の**非線形オシレータ（Matsuokaオシレータ、van der Polオシレータ等）**が位相結合し、足の周期運動パターン（歩容）を生成します。<source-chip title="IEEE Access" url="https://doi.org/10.1109/access.2018.2799145" />

### 下位層：逆運動学による関節角度
CPGの出力（足先の目標位置軌道）を逆運動学で関節角度に変換。

### 実用例
- **六足ロボット**：単一パラメータでwave（波状）→ tetrapod → tripod（三脚）歩容を連続的に遷移。<source-chip title="IEEE Access" url="https://doi.org/10.1109/access.2018.2799145" />
- **Unitree Go1**：CPGのパラメータをオンライン最適化し、3分以内に摩擦変化・荷重変化に適応した省エネ歩容を獲得。<source-chip title="arXiv" url="https://arxiv.org/html/2410.16417v1" />
- **FPGA実装**：CPGをアナログ/デジタル回路に実装し、μW級の超低消費電力で歩行制御。<source-chip title="ScienceDirect" url="https://www.sciencedirect.com/science/article/abs/pii/S0893608013001123" />

---

## 4. 強化学習 + MPC（最新のハイブリッド手法）

Boston Dynamicsは2024年、Spotの制御に**強化学習（RL）**を導入しました。MPCの上位層に学習された方策を置くことで、複数MPCの並列評価を不要にし、計算コストを削減。<source-chip title="Boston Dynamics Blog" url="https://bostondynamics.com/blog/starting-on-the-right-foot-with-reinforcement-learning/" />

### アーキテクチャ
```
速度指令 → RL方策（歩行パターン選択）→ 単一MPC → WBC → 関節トルク
```

- RLは「どの歩行パターンが最適か」を学習
- MPCは「接地力の最適化」を担当
- 両者の役割を明確に分離

---

## 5. 手法の比較

---

## まとめ

「進む方向を伝えて足を動かす」制御は、**「上位の速度指令 → 中位の歩行パターン・力計画 → 下位の関節トルク」**という3層構造で実現されています。

- **四足ロボット**：MPC + WBC が実用上の標準
- **二足ロボット**：ZMP + Preview制御 が確立された手法
- **六足・特殊構造**：CPG が生体模倣的で効率的
- **最新トレンド**：RLで上位層を置き換え、MPCを下位層に残すハイブリッド化

いずれの手法も、「上位の指令を、足の物理的な動きに変換する」という同じ階層構造を持っており、違いは主に**中位層の数学的モデル**（剛体モデル、ZMP、オシレータ、ニューラルネット）にあります。


