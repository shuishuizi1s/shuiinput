import unittest

import torch

from model import BOS, V, Inference, ShuiNext
from train import pair_loss


class ModelTests(unittest.TestCase):
    def setUp(self):
        torch.manual_seed(42)
        torch.set_num_threads(2)
        self.net = ShuiNext().eval()

    def test_shift_bos_context_padding_and_prediction(self):
        wrapper = Inference(self.net)
        packed = torch.zeros((6, 16, 3), dtype=torch.int32)
        packed[0, :4, 0] = torch.tensor([BOS, 23, 24, 49])
        packed[0, :4, 1] = torch.tensor([23, 24, 49, 50])
        packed[0, 2, 2] = 1
        scores, logits = wrapper(packed)
        for t, target in enumerate([23, 24, 49, 50]):
            ref = self.net(packed[:1, :t+1, 0])[0, -1]
            torch.testing.assert_close(scores[0, t], ref.log_softmax(-1)[target])
            if t == 2:
                torch.testing.assert_close(logits, ref)
        torch.testing.assert_close(wrapper(packed[:1])[1], logits)
        packed[:, 4:, 0] = torch.randint(4, V, (6, 12))
        torch.testing.assert_close(wrapper(packed)[0][0, :4], scores[0, :4])

    def test_pair_masks_context_and_uses_mean(self):
        pairs = torch.zeros((1, 51), dtype=torch.long)
        pairs[0, 0] = 2
        pairs[0, 1:6] = torch.tensor([BOS, 23, 24, 25, 26])
        pairs[0, 26:30] = torch.tensor([BOS, 23, 24, 27])
        loss, win = pair_loss(self.net, pairs)
        lp = self.net(pairs[:, 1:5]).log_softmax(-1)[0]
        pos = (lp[2, 25] + lp[3, 26]) / 2
        neg = lp[2, 27]
        expected = -pos + .3 * torch.nn.functional.softplus((.2 - pos + neg) / .5)
        torch.testing.assert_close(loss, expected)
        self.assertEqual(win.item(), float(pos > neg))


if __name__ == "__main__":
    unittest.main()
