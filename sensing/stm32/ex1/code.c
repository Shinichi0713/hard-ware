// ============================================================================
// 例題：距離感知ゲート制御システム（Nucleo-F103RB 版）
// マイコン：STM32 Nucleo-F103RB
// センサー：HC-SR04 超音波距離センサー
// アクチュエータ：SG90 サーボモーター
// 
// 【ピン接続（Arduino 互換ヘッダー）】
// - HC-SR04 TRIG → nucleo:D2（PA10）
// - HC-SR04 ECHO → nucleo:D3（PB3）
// - サーボ PWM   → nucleo:D9（PC7）
// - 電源 VCC     → nucleo:5V
// - 電源 GND     → nucleo:GND
//
// 【動作仕様】
// - 物体が 30cm 以内に近づいたらゲート開放（サーボ 90°）
// - 物体が 30cm より離れたらゲート閉鎖（サーボ 0°）
// - 制御周期：100ms（10Hz）
//
// 【階層型制御の対応】
// - 下位層（L0）：距離取得・サーボPWM駆動（100ms周期）
// - 上位層（L1）：閾値判断・状態遷移（ゲート開/閉の決定）
// ============================================================================

#include <Servo.h>

// ピン定義（Arduino 互換ピン番号）
#define TRIG_PIN    D2      // HC-SR04 Trig → nucleo:D2 (PA10)
#define ECHO_PIN    D3      // HC-SR04 Echo → nucleo:D3 (PB3)
#define SERVO_PIN   D9      // SG90 PWM   → nucleo:D9 (PC7)

// パラメータ
#define THRESHOLD_CM    30      // ゲート開放閾値 [cm]
#define CONTROL_PERIOD  100     // 制御周期 [ms]
#define SERVO_OPEN      90      // 開放角度
#define SERVO_CLOSE     0       // 閉鎖角度

// グローバルオブジェクト
Servo gateServo;

// 状態定義（上位層の状態マシン）
enum GateState {
  STATE_IDLE,         // 待機中
  STATE_OPEN,         // ゲト開放中
  STATE_CLOSE         // ゲート閉鎖中
};

GateState currentState = STATE_CLOSE;
unsigned long lastControlTime = 0;
float currentDistance = 0.0;

// ============================================================================
// 下位層（L0）：センサー読み取り関数
// HC-SR04 から距離 [cm] を取得
// ============================================================================
float readDistance() {
  // Trig に 10us のルスを送信
  digitalWrite(TRIG_PIN, LOW);
  delayMicroseconds(2);
  digitalWrite(TRIG_PIN, HIGH);
  delayMicroseconds(10);
  digitalWrite(TRIG_PIN, LOW);

  // Echo のパルス幅を計測（タイムアウト 30ms）
  long duration = pulseIn(ECHO_PIN, HIGH, 30000);

  if (duration == 0) {
    return -1.0;  // エラー（非検知）
  }

  // 距離計算：duration[us] / 58 = 距離[cm]
  float distance = duration / 58.0;
  return distance;
}

// ============================================================================
// 下位層（L0）：アクチュエータ駆動関数
// サーボ角度を指令（0°〜180°）
// ============================================================================
void driveServo(int angle) {
  angle = constrain(angle, 0, 180);
  gateServo.write(angle);
}

// ============================================================================
// 上位層（L1）：状態遷移・判断ロジック
// 距離データからゲートの開閉を決定
// ============================================================================
GateState decideState(float distance) {
  if (distance < 0) {
    return currentState;  // センサーエラー時は状態維持
  }

  if (distance <= THRESHOLD_CM) {
    return STATE_OPEN;
  } else {
    return STATE_CLOSE;
  }
}

// ============================================================================
// セットアップ
// ============================================================================
void setup() {
  Serial.begin(115200);
  while (!Serial) { ; }  // USB CDC 待機

  // ピン初期化
  pinMode(TRIG_PIN, OUTPUT);
  pinMode(ECHO_PIN, INPUT);
  digitalWrite(TRIG_PIN, LOW);

  // サーボ初期化
  gateServo.attach(SERVO_PIN);
  driveServo(SERVO_CLOSE);

  Serial.println("========================================");
  Serial.println(" 距離感知ゲート制御システム 起動");
  Serial.println(" Nucleo-F103RB + HC-SR04 + SG90");
  Serial.println("========================================");
  Serial.print("閾値距離: ");
  Serial.print(THRESHOLD_CM);
  Serial.println(" cm");
  Serial.println("[接続] TRIG→D2 | ECHO→D3 | SERVO→D9");
}

// ============================================================================
// メインループ
// ============================================================================
void loop() {
  unsigned long now = millis();

  // 制御周期管理（10Hz = 100ms）
  if (now - lastControlTime >= CONTROL_PERIOD) {
    lastControlTime = now;

    // ---- L0: センサー読み取り ----
    currentDistance = readDistance();

    // ---- L1: 状態判断 ----
    GateState newState = decideState(currentDistance);

    // ---- L0: アクチュエータ駆動 ----
    if (newState != currentState) {
      currentState = newState;

      switch (currentState) {
        case STATE_OPEN:
          driveServo(SERVO_OPEN);
          Serial.println("[STATE] >>> ゲート開放 <<<");
          break;

        case STATE_CLOSE:
          driveServo(SERVO_CLOSE);
          Serial.println("[STATE] --- ゲート閉鎖 ---");
          break;

        default:
          break;
      }
    }

    // ---- デバッグ出力 ----
    Serial.print("[L0] 距離: ");
    if (currentDistance < 0) {
      Serial.print("ERROR");
    } else {
      Serial.print(currentDistance, 1);
      Serial.print(" cm");
    }
    Serial.print(" | [L1] 状態: ");
    Serial.println(currentState == STATE_OPEN ? "OPEN" : "CLOSE");
  }

  // 短い待機（CPU負荷軽減）
  delay(1);
}
